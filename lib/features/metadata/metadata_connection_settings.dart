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
  late final TextEditingController _apiKey;
  late final TextEditingController _signingKey;
  late final TextEditingController _userToken;
  bool _available = true;
  bool _busy = false;
  bool _showingLogin = false;
  String? _status;
  bool _isError = false;

  bool get _isPicComic => widget.provider == MetadataProviderId.piccomic;

  bool get _isEh => widget.provider == MetadataProviderId.ehentai;

  @override
  void initState() {
    super.initState();
    var address = '';
    var cover = '';
    var credentials = const PicComicCredentials.empty();
    try {
      _service = widget.service ?? MetadataService();
      address = _isPicComic
          ? ''
          : (_isEh ? _service.ehApiUrl : _service.jmBaseUrl);
      if (!_isEh && !_isPicComic) cover = _service.jmCoverBaseUrl;
      if (_isPicComic) credentials = _service.picComicCredentials;
    } catch (_) {
      _available = false;
      _isError = true;
      _status = 'Local information is unavailable'.tl;
    }
    _address = TextEditingController(text: address);
    _coverAddress = TextEditingController(text: cover);
    _apiKey = TextEditingController(text: credentials.apiKey);
    _signingKey = TextEditingController(text: credentials.signingKey);
    _userToken = TextEditingController(text: credentials.userToken);
  }

  @override
  void dispose() {
    _address.dispose();
    _coverAddress.dispose();
    _apiKey.dispose();
    _signingKey.dispose();
    _userToken.dispose();
    super.dispose();
  }

  Future<void> _login() async {
    if (_busy || !_available) return;
    FocusScope.of(context).unfocus();
    final credentials = _credentials;
    try {
      credentials.validateApplication();
    } on FormatException catch (error) {
      setState(() {
        _isError = true;
        _status = error.message.tl;
      });
      return;
    }
    setState(() {
      _busy = true;
      _showingLogin = true;
      _status = null;
    });
    try {
      final result = await showDialog<PicComicCredentials>(
        context: context,
        barrierDismissible: false,
        builder: (context) =>
            _PicComicLoginDialog(service: _service, credentials: credentials),
      );
      if (!mounted || result == null) return;
      _userToken.text = result.userToken;
      setState(() {
        _isError = false;
        _status = 'User token filled. Save settings to keep it.'.tl;
      });
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _showingLogin = false;
        });
      }
    }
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
        if (_isPicComic) {
          await _service.configurePicComic(_credentials);
        } else if (_isEh) {
          await _service.configureEh(apiUrl: _address.text.trim());
        } else {
          await _service.configureJm(
            baseUrl: _address.text.trim(),
            coverBaseUrl: _coverAddress.text.trim(),
          );
        }
        if (!mounted) return;
        if (_isPicComic) {
          final credentials = _service.picComicCredentials;
          _apiKey.text = credentials.apiKey;
          _signingKey.text = credentials.signingKey;
          _userToken.text = credentials.userToken;
        } else {
          _address.text = _isEh ? _service.ehApiUrl : _service.jmBaseUrl;
          if (!_isEh) _coverAddress.text = _service.jmCoverBaseUrl;
        }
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
          picComicCredentials: _isPicComic ? _credentials : null,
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

  PicComicCredentials get _credentials => PicComicCredentials(
    apiKey: _apiKey.text,
    signingKey: _signingKey.text,
    userToken: _userToken.text,
  );

  Widget _credentialField(
    TextEditingController controller,
    String key,
    String label,
  ) => TextField(
    key: Key(key),
    controller: controller,
    enabled: _available && !_busy,
    obscureText: true,
    autocorrect: false,
    enableSuggestions: false,
    enableIMEPersonalizedLearning: false,
    keyboardType: TextInputType.visiblePassword,
    decoration: InputDecoration(
      labelText: label.tl,
      border: const OutlineInputBorder(),
    ),
    onChanged: _edited,
  );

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
            Text('PicComic reads one comic using the credentials below.'.tl),
            const SizedBox(height: 8),
            Text(
              'Credentials are stored in the local database without encryption. Clear all three fields and save to remove them.'
                  .tl,
            ),
            const SizedBox(height: 16),
            _credentialField(_apiKey, 'piccomic-api-key', 'API Key'),
            const SizedBox(height: 16),
            _credentialField(
              _signingKey,
              'piccomic-signing-key',
              'Signing key',
            ),
            const SizedBox(height: 16),
            _credentialField(_userToken, 'piccomic-user-token', 'User token'),
            const SizedBox(height: 8),
            Text(
              'Login uses the API key and signing key above to obtain a user token. Your account and password are not saved.'
                  .tl,
            ),
            const SizedBox(height: 8),
            OutlinedButton(
              key: const Key('piccomic-login'),
              onPressed: _available && !_busy ? _login : null,
              child: Text('Login to fill user token'.tl),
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
                ? 'Tests the current credentials and comic reference. Testing does not save credentials or a comic binding.'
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
            child: Text((_isPicComic ? 'Test reading' : 'Test connection').tl),
          ),
          const SizedBox(height: 8),
          FilledButton(
            key: const Key('metadata-service-save'),
            onPressed: _available && !_busy ? () => _run(save: true) : null,
            child: Text('Save'.tl),
          ),
          if (_busy && !_showingLogin)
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

class _PicComicLoginDialog extends StatefulWidget {
  const _PicComicLoginDialog({
    required this.service,
    required this.credentials,
  });

  final MetadataService service;
  final PicComicCredentials credentials;

  @override
  State<_PicComicLoginDialog> createState() => _PicComicLoginDialogState();
}

class _PicComicLoginDialogState extends State<_PicComicLoginDialog> {
  static const _loginErrors = {
    'Provide the PicComic API key and signing key.',
    'Enter your PicComic account and password.',
    'PicComic login failed. Check your account and application credentials.',
    'Invalid PicComic login response.',
    'PicComic credentials contain invalid characters.',
    'Unable to prepare the PicComic request.',
    'The metadata request timed out.',
    'Unable to connect to the metadata source.',
    'Metadata requests require an HTTP proxy with a host and port.',
    'The metadata site moved. Check the source address.',
    'The metadata source is busy. Please try again later.',
    'The metadata source returned an error.',
    'The metadata response is too large.',
    'The metadata response is empty.',
    'The metadata response is not valid text.',
  };

  final _account = TextEditingController();
  final _password = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _account.dispose();
    _password.clear();
    _password.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final credentials = await widget.service.loginPicComic(
        account: _account.text,
        password: _password.text,
        credentials: widget.credentials,
      );
      if (!mounted) return;
      _password.clear();
      Navigator.of(context).pop(credentials);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        final message = error.toString().replaceFirst(
          RegExp(r'^(?:Exception|FormatException|StateError):\s*'),
          '',
        );
        _error =
            (_loginErrors.contains(message)
                    ? message
                    : 'PicComic login failed. Check your account and application credentials.')
                .tl;
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_busy,
    child: AlertDialog(
      title: Text('PicComic login'.tl),
      content: SingleChildScrollView(
        child: SizedBox(
          width: 360,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                key: const Key('piccomic-login-account'),
                controller: _account,
                enabled: !_busy,
                autocorrect: false,
                enableSuggestions: false,
                enableIMEPersonalizedLearning: false,
                keyboardType: TextInputType.emailAddress,
                textInputAction: TextInputAction.next,
                decoration: InputDecoration(labelText: 'Account'.tl),
              ),
              const SizedBox(height: 16),
              TextField(
                key: const Key('piccomic-login-password'),
                controller: _password,
                enabled: !_busy,
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
                enableIMEPersonalizedLearning: false,
                keyboardType: TextInputType.visiblePassword,
                textInputAction: TextInputAction.done,
                onSubmitted: (_) => _submit(),
                decoration: InputDecoration(labelText: 'Password'.tl),
              ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 16),
                  child: Text(
                    _error!,
                    key: const Key('piccomic-login-error'),
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
              if (_busy)
                const Padding(
                  padding: EdgeInsets.only(top: 16),
                  child: Center(child: CircularProgressIndicator()),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
          child: Text('Cancel'.tl),
        ),
        FilledButton(
          key: const Key('piccomic-login-submit'),
          onPressed: _busy ? null : _submit,
          child: Text('Login'.tl),
        ),
      ],
    ),
  );
}
