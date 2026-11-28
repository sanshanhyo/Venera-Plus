#!/usr/bin/env python3
"""Compile only the locked QuickJS FFI library for metadata host tests."""

import argparse
import json
from pathlib import Path
import subprocess
import sys
from urllib.parse import unquote, urljoin, urlparse


CMAKE_SOURCE = r'''cmake_minimum_required(VERSION 3.16)
project(metadata_test_runtime LANGUAGES C CXX)
find_package(Threads REQUIRED)
include("${QUICKJS_PACKAGE}/cxx/quickjs.cmake")
set_target_properties(quickjs PROPERTIES POSITION_INDEPENDENT_CODE ON)
add_library(flutter_qjs_plugin SHARED "${QUICKJS_PACKAGE}/cxx/ffi.cpp")
target_compile_features(flutter_qjs_plugin PRIVATE cxx_std_17)
target_link_libraries(flutter_qjs_plugin PRIVATE quickjs Threads::Threads ${CMAKE_DL_LIBS})
if(UNIX)
  target_link_libraries(flutter_qjs_plugin PRIVATE m)
endif()
if(APPLE)
  set_target_properties(flutter_qjs_plugin PROPERTIES
    FRAMEWORK TRUE OUTPUT_NAME flutter_qjs)
endif()
'''


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', default='build/metadata-runtime')
    args = parser.parse_args()
    if sys.platform not in ('linux', 'darwin'):
        parser.error('This helper supports Linux and macOS host tests.')

    package_config = Path('.dart_tool/package_config.json').resolve()
    packages = json.loads(package_config.read_text(encoding='utf-8'))['packages']
    entry = next(package for package in packages if package['name'] == 'flutter_qjs')
    uri = urlparse(urljoin(package_config.as_uri(), entry['rootUri']))
    if uri.scheme != 'file':
        raise RuntimeError('The resolved QuickJS package must be a local file.')
    package = Path(unquote(uri.path)).resolve()
    for required in ('cxx/quickjs.cmake', 'cxx/ffi.cpp'):
        if not (package / required).is_file():
            raise RuntimeError('Run Flutter pub get with the locked dependencies first.')

    output = Path(args.output).resolve()
    source = output / 'cmake-source'
    native = output / 'native'
    source.mkdir(parents=True, exist_ok=True)
    (source / 'CMakeLists.txt').write_text(CMAKE_SOURCE, encoding='utf-8')
    subprocess.run([
        'cmake', '-S', str(source), '-B', str(native),
        '-DCMAKE_BUILD_TYPE=Release', f'-DQUICKJS_PACKAGE={package}',
    ], check=True)
    subprocess.run(['cmake', '--build', str(native), '--parallel', '2'], check=True)
    library = native / (
        'flutter_qjs.framework/flutter_qjs' if sys.platform == 'darwin'
        else 'libflutter_qjs_plugin.so'
    )
    if not library.is_file():
        raise RuntimeError('The QuickJS FFI test library was not produced.')
    print(f'QuickJS test library ready: {library}')


if __name__ == '__main__':
    main()
