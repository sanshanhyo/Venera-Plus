import 'package:flutter/material.dart';
import 'package:venera_plus/components/pop_up_widget.dart';
import 'package:venera_plus/features/metadata/metadata_models.dart';
import 'package:venera_plus/features/metadata/metadata_module.dart';
import 'package:venera_plus/features/metadata/metadata_service.dart';
import 'package:venera_plus/foundation/translations.dart';

class MetadataModuleInstallationPage extends StatefulWidget {
  const MetadataModuleInstallationPage({super.key, this.service});
  final MetadataService? service;

  @override
  State<MetadataModuleInstallationPage> createState() => _InstallationState();
}

class _InstallationState extends State<MetadataModuleInstallationPage> {
  late final MetadataService _service;
  List<MetadataModuleCatalogItem>? _catalog;
  Set<MetadataProviderId> _installed = {};
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _service = widget.service ?? MetadataService();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final installed = await _service.installedModuleProviders();
      final catalog = await _service.availableModules();
      if (!mounted) return;
      setState(() {
        _installed = installed;
        _catalog = catalog;
      });
    } catch (_) {
      if (mounted)
        setState(
          () =>
              _error = 'Metadata module download failed. Please try again.'.tl,
        );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _install(MetadataProviderId provider) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await _service.installModule(provider);
      if (!mounted) return;
      setState(() => _installed.add(provider));
    } catch (_) {
      if (mounted)
        setState(() => _error = 'Invalid metadata module package.'.tl);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => PopUpWidgetScaffold(
    title: 'Add metadata plugin'.tl,
    body: SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Plugins are downloaded from the GitHub repository below and verified before installation.'
                .tl,
          ),
          const SizedBox(height: 8),
          const SelectableText('sanshanhyo/Venera-Plus · metadata-modules'),
          const SizedBox(height: 16),
          for (final item in _catalog ?? <MetadataModuleCatalogItem>[]) ...[
            if (MetadataProviderId.available.any((p) => p.name == item.id))
              ListTile(
                title: Text(
                  MetadataProviderId.values.byName(item.id).displayName,
                ),
                subtitle: Text(
                  'Version @version'.tlParams({'version': item.version}),
                ),
                trailing: FilledButton(
                  key: Key('metadata-install-${item.id}'),
                  onPressed:
                      _busy ||
                          _installed.contains(
                            MetadataProviderId.values.byName(item.id),
                          )
                      ? null
                      : () =>
                            _install(MetadataProviderId.values.byName(item.id)),
                  child: Text(
                    _installed.contains(
                          MetadataProviderId.values.byName(item.id),
                        )
                        ? 'Installed'.tl
                        : 'Install'.tl,
                  ),
                ),
              ),
          ],
          if (_busy)
            const Center(
              child: Padding(
                padding: EdgeInsets.all(16),
                child: CircularProgressIndicator(),
              ),
            ),
          if (_error != null) ...[
            Text(
              _error!,
              key: const Key('metadata-install-error'),
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
            TextButton(
              onPressed: _busy ? null : _load,
              child: Text('Retry'.tl),
            ),
          ],
        ],
      ),
    ),
  );
}
