import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:venera_plus/features/metadata/metadata_connection_settings.dart';
import 'package:venera_plus/features/metadata/metadata_models.dart';
import 'package:venera_plus/features/metadata/metadata_service.dart';

void main() {
  testWidgets('EH tests draft configuration and saves only on confirmation', (
    tester,
  ) async {
    final service = _Service();
    await _pump(tester, service, MetadataProviderId.ehentai);
    await tester.enterText(
      find.byKey(const Key('metadata-service-address')),
      'https://api.example/api.php',
    );
    await _tap(tester, 'metadata-service-test');
    expect(service.tests.single, [
      MetadataProviderId.ehentai,
      'https://api.example/api.php',
      null,
      null,
    ]);
    expect(service.ehApiUrl, 'https://api.e-hentai.org/api.php');
    expect(service.saves, 0);
    expect(find.text('Connection successful'), findsOneWidget);
    await _tap(tester, 'metadata-service-save');
    expect(service.ehApiUrl, 'https://api.example/api.php');
    expect(service.saves, 1);
  });

  testWidgets('JMComic tests both draft addresses without saving', (
    tester,
  ) async {
    final service = _Service();
    await _pump(tester, service, MetadataProviderId.jmcomic);
    expect(find.text('JMComic'), findsOneWidget);
    await tester.enterText(
      find.byKey(const Key('metadata-service-address')),
      'https://jm.example',
    );
    await tester.enterText(
      find.byKey(const Key('metadata-service-cover-address')),
      'https://cover.example',
    );
    await _tap(tester, 'metadata-service-test');
    expect(service.tests.single, [
      MetadataProviderId.jmcomic,
      null,
      'https://jm.example',
      'https://cover.example',
    ]);
    expect(service.saves, 0);
    await _tap(tester, 'metadata-service-save');
    expect(service.jmBaseUrl, 'https://jm.example');
    expect(service.jmCoverBaseUrl, 'https://cover.example');
  });

  testWidgets('PicComic tests draft credentials and saves explicitly', (
    tester,
  ) async {
    final service = _Service();
    await _pump(tester, service, MetadataProviderId.piccomic);
    expect(find.text('PicComic'), findsOneWidget);
    expect(find.byKey(const Key('metadata-service-save')), findsOneWidget);
    for (final key in [
      'piccomic-api-key',
      'piccomic-signing-key',
      'piccomic-user-token',
    ]) {
      final field = tester.widget<TextField>(find.byKey(Key(key)));
      expect(field.obscureText, isTrue);
      expect(field.autocorrect, isFalse);
      expect(field.enableSuggestions, isFalse);
      expect(field.enableIMEPersonalizedLearning, isFalse);
    }
    const reference = 'pika://comic/0123456789abcdef01234567/';
    await tester.enterText(
      find.byKey(const Key('metadata-service-address')),
      reference,
    );
    await tester.enterText(
      find.byKey(const Key('piccomic-api-key')),
      'draft-api',
    );
    await tester.enterText(
      find.byKey(const Key('piccomic-signing-key')),
      'draft-signing',
    );
    await tester.enterText(
      find.byKey(const Key('piccomic-user-token')),
      'draft-token',
    );
    await _tap(tester, 'metadata-service-test');
    expect(service.picComicReference, reference);
    expect(service.testCredentials!.apiKey, 'draft-api');
    expect(service.testCredentials!.signingKey, 'draft-signing');
    expect(service.testCredentials!.userToken, 'draft-token');
    expect(service.picComicCredentials.isEmpty, isTrue);
    expect(service.saves, 0);
    await _tap(tester, 'metadata-service-save');
    expect(service.picComicCredentials.apiKey, 'draft-api');
    expect(service.picComicCredentials.signingKey, 'draft-signing');
    expect(service.picComicCredentials.userToken, 'draft-token');
    expect(service.saves, 1);
  });

  testWidgets('PicComic login fills a draft token and requires explicit save', (
    tester,
  ) async {
    final service = _Service();
    await _pump(tester, service, MetadataProviderId.piccomic);
    await tester.enterText(
      find.byKey(const Key('piccomic-api-key')),
      'draft-api',
    );
    await tester.enterText(
      find.byKey(const Key('piccomic-signing-key')),
      'draft-key',
    );
    await _tap(tester, 'piccomic-login');
    final passwordField = tester.widget<TextField>(
      find.byKey(const Key('piccomic-login-password')),
    );
    expect(passwordField.obscureText, isTrue);
    expect(passwordField.enableSuggestions, isFalse);
    expect(passwordField.enableIMEPersonalizedLearning, isFalse);
    await tester.enterText(
      find.byKey(const Key('piccomic-login-account')),
      'qa@example.test',
    );
    await tester.enterText(
      find.byKey(const Key('piccomic-login-password')),
      'test-password',
    );
    await _tap(tester, 'piccomic-login-submit');
    expect(service.loginAccount, 'qa@example.test');
    expect(service.loginPassword, 'test-password');
    expect(service.loginCredentials!.apiKey, 'draft-api');
    expect(service.loginCredentials!.signingKey, 'draft-key');
    expect(find.byKey(const Key('piccomic-login-password')), findsNothing);
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('piccomic-user-token')))
          .controller!
          .text,
      'login-token',
    );
    expect(service.picComicCredentials.isEmpty, isTrue);
    expect(service.saves, 0);
    expect(
      find.text('User token filled. Save settings to keep it.'),
      findsOneWidget,
    );
    await _tap(tester, 'metadata-service-save');
    expect(service.picComicCredentials.userToken, 'login-token');
    expect(service.saves, 1);
  });

  testWidgets(
    'PicComic login scrolls above a keyboard and prevents duplicate submission',
    (tester) async {
      tester.view.physicalSize = const Size(600, 600);
      tester.view.devicePixelRatio = 1;
      tester.view.viewInsets = const FakeViewPadding(bottom: 220);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetViewInsets);
      final service = _Service()
        ..pendingLogin = Completer<PicComicCredentials>();
      await _pump(tester, service, MetadataProviderId.piccomic);
      await tester.enterText(
        find.byKey(const Key('piccomic-api-key')),
        'draft-api',
      );
      await tester.enterText(
        find.byKey(const Key('piccomic-signing-key')),
        'draft-key',
      );
      await _tap(tester, 'piccomic-login');
      await tester.enterText(
        find.byKey(const Key('piccomic-login-account')),
        'qa@example.test',
      );
      final password = find.byKey(const Key('piccomic-login-password'));
      await tester.ensureVisible(password);
      await tester.enterText(password, 'test-password');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      final submit = find.byKey(const Key('piccomic-login-submit'));
      expect(tester.widget<FilledButton>(submit).onPressed, isNull);
      expect(service.loginCalls, 1);
      expect(tester.takeException(), isNull);
      service.pendingLogin!.complete(
        const PicComicCredentials(
          apiKey: 'draft-api',
          signingKey: 'draft-key',
          userToken: 'login-token',
        ),
      );
      await tester.pumpAndSettle();
      expect(service.saves, 0);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('PicComic login failure keeps drafts and hides unknown errors', (
    tester,
  ) async {
    final service = _Service()
      ..loginError = Exception('test-password reflected');
    await _pump(tester, service, MetadataProviderId.piccomic);
    await tester.enterText(
      find.byKey(const Key('piccomic-api-key')),
      'draft-api',
    );
    await tester.enterText(
      find.byKey(const Key('piccomic-signing-key')),
      'draft-key',
    );
    await tester.enterText(
      find.byKey(const Key('piccomic-user-token')),
      'old-token',
    );
    await _tap(tester, 'piccomic-login');
    await tester.enterText(
      find.byKey(const Key('piccomic-login-account')),
      'qa@example.test',
    );
    await tester.enterText(
      find.byKey(const Key('piccomic-login-password')),
      'test-password',
    );
    await _tap(tester, 'piccomic-login-submit');
    expect(find.text('test-password reflected'), findsNothing);
    expect(
      find.text(
        'PicComic login failed. Check your account and application credentials.',
      ),
      findsOneWidget,
    );
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('piccomic-user-token')))
          .controller!
          .text,
      'old-token',
    );
    expect(service.saves, 0);
  });

  testWidgets(
    'PicComic login requires application credentials before opening',
    (tester) async {
      final service = _Service();
      await _pump(tester, service, MetadataProviderId.piccomic);
      await _tap(tester, 'piccomic-login');
      expect(find.byKey(const Key('piccomic-login-account')), findsNothing);
      expect(
        find.text('Provide the PicComic API key and signing key.'),
        findsOneWidget,
      );
      expect(service.loginCredentials, isNull);
    },
  );

  testWidgets('PicComic loads saved credentials and can clear all fields', (
    tester,
  ) async {
    final service = _Service()
      ..picComicCredentials = const PicComicCredentials(
        apiKey: 'saved-api',
        signingKey: 'saved-key',
        userToken: 'saved-token',
      );
    await _pump(tester, service, MetadataProviderId.piccomic);
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('piccomic-api-key')))
          .controller!
          .text,
      'saved-api',
    );
    for (final key in [
      'piccomic-api-key',
      'piccomic-signing-key',
      'piccomic-user-token',
    ]) {
      await tester.enterText(find.byKey(Key(key)), '');
    }
    await _tap(tester, 'metadata-service-save');
    expect(service.picComicCredentials.isEmpty, isTrue);
    expect(service.saves, 1);
  });

  testWidgets(
    'PicComic rejects partial credentials without overwriting saved values',
    (tester) async {
      final service = _Service()
        ..picComicCredentials = const PicComicCredentials(
          apiKey: 'saved-api',
          signingKey: 'saved-key',
          userToken: 'saved-token',
        );
      await _pump(tester, service, MetadataProviderId.piccomic);
      await tester.enterText(find.byKey(const Key('piccomic-user-token')), '');
      await _tap(tester, 'metadata-service-save');
      expect(service.saves, 0);
      expect(service.picComicCredentials.userToken, 'saved-token');
      expect(find.byKey(const Key('metadata-service-status')), findsOneWidget);
      expect(find.text('Settings saved'), findsNothing);
    },
  );

  testWidgets('test failure is visible and pending tests disable edits', (
    tester,
  ) async {
    final service = _Service()..pending = Completer<void>();
    await _pump(tester, service, MetadataProviderId.ehentai);
    await tester.tap(find.byKey(const Key('metadata-service-test')));
    await tester.pump();
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('metadata-service-address')))
          .enabled,
      isFalse,
    );
    expect(
      tester
          .widget<FilledButton>(find.byKey(const Key('metadata-service-save')))
          .onPressed,
      isNull,
    );
    service.pending!.completeError(
      Exception('Metadata source refused access.'),
    );
    await tester.pumpAndSettle();
    expect(find.text('Metadata source refused access.'), findsOneWidget);
    expect(service.saves, 0);
  });

  testWidgets('leaving during connection test safely ignores completion', (
    tester,
  ) async {
    final service = _Service()..pending = Completer<void>();
    await _pump(tester, service, MetadataProviderId.ehentai);
    await tester.tap(find.byKey(const Key('metadata-service-test')));
    await tester.pump();
    await tester.pumpWidget(const SizedBox());
    service.pending!.complete();
    await tester.pump();
    expect(tester.takeException(), isNull);
  });
}

Future<void> _pump(
  WidgetTester tester,
  _Service service,
  MetadataProviderId provider,
) async {
  await tester.pumpWidget(
    MaterialApp(
      home: MetadataConnectionSettingsPage(
        provider: provider,
        service: service,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, String key) async {
  final finder = find.byKey(Key(key));
  await tester.ensureVisible(finder);
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

class _Service implements MetadataService {
  @override
  String ehApiUrl = 'https://api.e-hentai.org/api.php';
  @override
  String jmBaseUrl = 'https://18comic.vip';
  @override
  String jmCoverBaseUrl = 'https://images.example';
  @override
  PicComicCredentials picComicCredentials = const PicComicCredentials.empty();
  PicComicCredentials? testCredentials;
  String? picComicReference;
  int saves = 0;
  final tests = <List<Object?>>[];
  Completer<void>? pending;

  String? loginAccount;
  String? loginPassword;
  PicComicCredentials? loginCredentials;
  Object? loginError;
  int loginCalls = 0;
  Completer<PicComicCredentials>? pendingLogin;

  @override
  Future<PicComicCredentials> loginPicComic({
    required String account,
    required String password,
    required PicComicCredentials credentials,
  }) async {
    loginCalls++;
    loginAccount = account;
    loginPassword = password;
    loginCredentials = credentials;
    if (loginError != null) throw loginError!;
    if (pendingLogin != null) return pendingLogin!.future;
    return PicComicCredentials(
      apiKey: credentials.apiKey,
      signingKey: credentials.signingKey,
      userToken: 'login-token',
    );
  }

  @override
  Future<void> configureEh({String? apiUrl}) async {
    ehApiUrl = apiUrl!;
    saves++;
  }

  @override
  Future<void> configureJm({
    required String baseUrl,
    required String coverBaseUrl,
  }) async {
    jmBaseUrl = baseUrl;
    jmCoverBaseUrl = coverBaseUrl;
    saves++;
  }

  @override
  Future<void> configurePicComic(PicComicCredentials credentials) async {
    credentials.validate(allowEmpty: true);
    picComicCredentials = credentials;
    saves++;
  }

  @override
  Future<void> testConnection(
    MetadataProviderId provider, {
    String? ehApiUrl,
    String? jmBaseUrl,
    String? jmCoverBaseUrl,
    String? picComicReference,
    PicComicCredentials? picComicCredentials,
  }) async {
    this.picComicReference = picComicReference;
    testCredentials = picComicCredentials;
    tests.add([provider, ehApiUrl, jmBaseUrl, jmCoverBaseUrl]);
    await pending?.future;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
