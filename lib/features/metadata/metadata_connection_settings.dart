import 'package:flutter/material.dart';
import 'package:venera_plus/components/pop_up_widget.dart';
import 'package:venera_plus/features/metadata/metadata_models.dart';
import 'package:venera_plus/features/metadata/metadata_service.dart';
import 'package:venera_plus/foundation/translations.dart';

class MetadataConnectionSettingsPage extends StatefulWidget {
  const MetadataConnectionSettingsPage({
    super.key,
    required this.provider,
    this.service,
    this.onChanged,
  });

  final MetadataProviderId provider;
  final MetadataService? service;
  final VoidCallback? onChanged;

  @override
  State<MetadataConnectionSettingsPage> createState() =>
      _MetadataConnectionSettingsPageState();
}

class _MetadataConnectionSettingsPageState
    extends State<MetadataConnectionSettingsPage> {
  late final MetadataService _service;
  late final TextEditingController _address;
  late final TextEditingController _coverAddress;
  bool _available = true;
  bool _busy = false;
  String? _status;
  bool _isError = false;

  bool get _isPicComic => widget.provider == MetadataProviderId.piccomic;

  bool get _isEh => widget.provider == MetadataProviderId.ehentai;

  @override
  void initState() {
    super.initState();
    var address = '';
    var cover = '';
    try {
      _service = widget.service ?? MetadataService();
      address = _isPicComic
          ? ''
          : (_isEh ? _service.ehApiUrl : _service.jmBaseUrl);
      if (!_isEh && !_isPicComic) cover = _service.jmCoverBaseUrl;
    } catch (_) {
      _available = false;
      _isError = true;
      _status = 'Local information is unavailable'.tl;
    }
    _address = TextEditingController(text: address);
    _coverAddress = TextEditingController(text: cover);
  }

  @override
  void dispose() {
    _address.dispose();
    _coverAddress.dispose();
    super.dispose();
  }

  Future<void> _run({required bool save}) async {
    if (_busy || !_available) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _status = null;
    });
    try {
      if (save) {
        if (_isEh) {
          await _service.configureEh(apiUrl: _address.text.trim());
        } else {
          await _service.configureJm(
            baseUrl: _address.text.trim(),
            coverBaseUrl: _coverAddress.text.trim(),
          );
        }
        if (!mounted) return;
        _address.text = _isEh ? _service.ehApiUrl : _service.jmBaseUrl;
        if (!_isEh) _coverAddress.text = _service.jmCoverBaseUrl;
        widget.onChanged?.call();
      } else {
        await _service.testConnection(
          widget.provider,
          ehApiUrl: _isEh ? _address.text.trim() : null,
          jmBaseUrl: _isEh || _isPicComic ? null : _address.text.trim(),
          jmCoverBaseUrl: _isEh || _isPicComic
              ? null
              : _coverAddress.text.trim(),
          picComicReference: _isPicComic ? _address.text.trim() : null,
        );
      }
      if (!mounted) return;
      setState(() {
        _isError = false;
        _status = save ? 'Settings saved'.tl : 'Connection successful'.tl;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _isError = true;
        _status = error
            .toString()
            .replaceFirst(
              RegExp(r'^(?:Exception|FormatException|StateError):\s*'),
              '',
            )
            .tl;
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _edited(String _) => setState(() => _status = null);

  @override
  Widget build(BuildContext context) => PopUpWidgetScaffold(
    title: widget.provider.displayName,
    body: SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'These settings also apply to Complete information for individual comics.'
                .tl,
          ),
          if (_isPicComic) ...[
            const SizedBox(height: 16),
            Text(
              'Install Picacg in Content sources and sign in there. PicComic uses that source to read information.'
                  .tl,
            ),
            const SizedBox(height: 8),
            Text(
              (_available && _service.picComicSourceAvailable
                      ? 'Picacg source is available'
                      : 'Picacg source is not installed or cannot load comic information')
                  .tl,
            ),
          ],
          const SizedBox(height: 16),
          TextField(
            key: const Key('metadata-service-address'),
            controller: _address,
            enabled: _available && !_busy,
            autocorrect: false,
            enableSuggestions: false,
            keyboardType: TextInputType.url,
            decoration: InputDecoration(
              labelText: _isPicComic
                  ? 'PicComic share link or ID'.tl
                  : (_isEh ? 'API address'.tl : 'Website address'.tl),
              border: const OutlineInputBorder(),
            ),
            onChanged: _edited,
          ),
          if (!_isEh && !_isPicComic) ...[
            const SizedBox(height: 16),
            TextField(
              key: const Key('metadata-service-cover-address'),
              controller: _coverAddress,
              enabled: _available && !_busy,
              autocorrect: false,
              enableSuggestions: false,
              keyboardType: TextInputType.url,
              decoration: InputDecoration(
                labelText: 'Cover address'.tl,
                border: const OutlineInputBorder(),
              ),
              onChanged: _edited,
            ),
          ],
          const SizedBox(height: 16),
          Text(
            _isPicComic
                ? 'Reads information using the installed Picacg source. Testing does not save a comic binding.'
                      .tl
                : _isEh
                ? 'Tests the metadata API using the current fields. Testing does not save settings.'
                      .tl
                : 'Tests the JMComic website using the current fields. Individual comics and covers are checked when fetching information. Testing does not save settings.'
                      .tl,
          ),
          const SizedBox(height: 16),
          OutlinedButton(
            key: const Key('metadata-service-test'),
            onPressed: _available && !_busy ? () => _run(save: false) : null,
            child: Text('Test connection'.tl),
          ),
          if (!_isPicComic) const SizedBox(height: 8),
          if (!_isPicComic)
            FilledButton(
              key: const Key('metadata-service-save'),
              onPressed: _available && !_busy ? () => _run(save: true) : null,
              child: Text('Save'.tl),
            ),
          if (_busy)
            const Padding(
              padding: EdgeInsets.all(16),
              child: Center(child: CircularProgressIndicator()),
            ),
          if (_status != null)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Text(
                _status!,
                key: const Key('metadata-service-status'),
                style: TextStyle(
                  color: _isError ? Theme.of(context).colorScheme.error : null,
                ),
              ),
            ),
        ],
      ),
    ),
  );
}
