import 'dart:convert';

import 'package:biometric_storage/biometric_storage.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:labcontrol/screens/login_screen.dart';
import 'package:labcontrol/services/api_service.dart';

class FakeBiometricStorage extends BiometricStorage {
  FakeBiometricStorage() : super.create();

  String? conteudo;
  int leituras = 0;
  int gravacoes = 0;
  AuthException? erro;

  @override
  Future<CanAuthenticateResponse> canAuthenticate() async =>
      CanAuthenticateResponse.success;

  @override
  Future<bool> linuxCheckAppArmorError() async => false;

  @override
  Future<BiometricStorageFile> getStorage(
    String name, {
    StorageFileInitOptions? options,
    bool forceInit = false,
    PromptInfo promptInfo = PromptInfo.defaultValues,
  }) async =>
      BiometricStorageFile(this, name, promptInfo);

  @override
  Future<String?> read(String name, PromptInfo promptInfo) async {
    leituras++;
    if (erro != null) throw erro!;
    return conteudo;
  }

  @override
  Future<void> write(
    String name,
    String content,
    PromptInfo promptInfo,
  ) async {
    gravacoes++;
    if (erro != null) throw erro!;
    conteudo = content;
  }

  @override
  Future<bool?> delete(String name, PromptInfo promptInfo) async {
    conteudo = null;
    return true;
  }
}

/// Reproduz o contrato do backend, validando a assinatura Ed25519.
class FakeBackend {
  final rotas = <String>[];
  String? deviceId;
  List<int>? chavePublica;
  bool revogado = false;
  bool indisponivel = false;

  http.Response _json(int status, Map<String, dynamic> body) =>
      http.Response(jsonEncode(body), status, headers: {
        'content-type': 'application/json; charset=utf-8',
      });

  Future<http.Response> responder(http.Request request) async {
    final rota = request.url.path.replaceFirst('/api/mobile/', '');
    final body = jsonDecode(request.body) as Map<String, dynamic>;
    rotas.add(rota);

    switch (rota) {
      case 'login/password/':
        return body['password'] == 'correta'
            ? _json(200, {'pairing_token': 'autorizacao'})
            : _json(401, {'detail': 'E-mail ou senha incorretos.'});

      case 'device/register/':
        expect(body['pairing_token'], 'autorizacao');
        expect(body.containsKey('password'), isFalse);
        deviceId = body['device_id'] as String;
        chavePublica = base64Decode(body['public_key'] as String);
        return _json(201, {'device_id': deviceId});

      case 'login/challenge/':
        if (indisponivel) return _json(503, {});
        if (revogado) {
          return _json(401, {
            'detail': 'Dispositivo não autorizado.',
            'code': 'device_relink_required',
          });
        }
        return _json(200, {'challenge': 'desafio'});

      case 'login/verify/':
        final valida = await Ed25519().verifyString(
          'desafio:$deviceId',
          signature: Signature(
            base64Decode(body['signature'] as String),
            publicKey: SimplePublicKey(
              chavePublica!,
              type: KeyPairType.ed25519,
            ),
          ),
        );
        expect(valida, isTrue);
        return _json(200, {'access': 'access', 'refresh': 'refresh'});
    }

    return _json(404, {});
  }
}

void main() {
  late FakeBiometricStorage biometria;
  late FakeBackend backend;

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    biometria = FakeBiometricStorage();
    BiometricStorage.instance = biometria;
    backend = FakeBackend();
  });

  Future<T> comBackend<T>(Future<T> Function() acao) =>
      http.runWithClient(acao, () => MockClient(backend.responder));

  Future<void> primeiroAcesso([String senha = 'correta']) => comBackend(
        () => ApiService.primeiroAcesso(email: 'a@b.com', senha: senha),
      );

  Future<void> login() => comBackend(ApiService.login);

  test('primeiro acesso vincula, autentica e pede biometria uma vez',
      () async {
    await primeiroAcesso();

    expect(backend.rotas, [
      'login/password/',
      'device/register/',
      'login/challenge/',
      'login/verify/',
    ]);
    expect(biometria.gravacoes, 1);
    expect(biometria.leituras, 0);
    expect(await ApiService.dispositivoVinculado(), isTrue);

    final salvos = await const FlutterSecureStorage().readAll();
    expect(salvos.values, isNot(contains('correta')));
  });

  test('próximo acesso usa somente a biometria', () async {
    await primeiroAcesso();
    await ApiService.restaurarSessao();
    backend.rotas.clear();

    await login();

    expect(backend.rotas, ['login/challenge/', 'login/verify/']);
    expect(biometria.leituras, 1);
  });

  test('senha incorreta não aciona a biometria nem vincula', () async {
    await expectLater(primeiroAcesso('errada'), throwsException);

    expect(biometria.gravacoes, 0);
    expect(await ApiService.dispositivoVinculado(), isFalse);
  });

  test('cancelar a biometria no primeiro acesso não vincula', () async {
    biometria.erro = AuthException(AuthExceptionCode.userCanceled, '');

    await expectLater(primeiroAcesso(), throwsException);

    expect(backend.rotas, ['login/password/']);
    expect(await ApiService.dispositivoVinculado(), isFalse);
  });

  test('falha após o vínculo preserva o acesso por biometria', () async {
    backend.indisponivel = true;
    await expectLater(primeiroAcesso(), throwsException);
    expect(await ApiService.dispositivoVinculado(), isTrue);

    backend.indisponivel = false;
    await login();
  });

  test('cancelamento, bloqueio e falha do servidor mantêm o vínculo',
      () async {
    await primeiroAcesso();

    for (final erro in [
      AuthException(AuthExceptionCode.userCanceled, ''),
      AuthException(AuthExceptionCode.unknown, 'Too many attempts.'),
    ]) {
      biometria.erro = erro;
      await expectLater(login(), throwsException);
      expect(await ApiService.dispositivoVinculado(), isTrue);
    }

    biometria.erro = null;
    backend.indisponivel = true;
    await expectLater(login(), throwsException);
    expect(await ApiService.dispositivoVinculado(), isTrue);
  });

  test('chave perdida, ilegível ou corrompida exige novo primeiro acesso',
      () async {
    final falhas = <void Function()>[
      () => biometria.conteudo = null,
      () => biometria.conteudo = 'corrompido',
      () => biometria.conteudo = '{}',
      () => biometria.erro = AuthException(
            AuthExceptionCode.unknown,
            'Unexpected authentication error. null',
          ),
    ];

    for (final provocarFalha in falhas) {
      biometria.erro = null;
      await primeiroAcesso();
      provocarFalha();

      await expectLater(login(), throwsA(isA<VinculoInvalidoException>()));
      expect(await ApiService.dispositivoVinculado(), isFalse);
    }
  });

  test('dispositivo revogado exige novo primeiro acesso', () async {
    await primeiroAcesso();
    backend.revogado = true;

    await expectLater(login(), throwsA(isA<VinculoInvalidoException>()));

    expect(await ApiService.dispositivoVinculado(), isFalse);
    expect(biometria.conteudo, isNull);
  });

  testWidgets('sem vínculo, exibe e-mail e senha', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: LoginScreen()));
    await tester.pumpAndSettle();

    expect(find.byType(TextFormField), findsNWidgets(2));
    expect(find.text('Entrar com biometria'), findsNothing);

    final botao = find.text('Entrar e ativar biometria');
    await tester.ensureVisible(botao);
    await tester.tap(botao);
    await tester.pumpAndSettle();

    expect(find.text('Informe seu e-mail.'), findsOneWidget);
    expect(find.text('Informe sua senha.'), findsOneWidget);
  });

  void mudarEstado(WidgetTester tester, List<AppLifecycleState> estados) {
    for (final estado in estados) {
      tester.binding.handleAppLifecycleStateChanged(estado);
    }
  }

  testWidgets('com vínculo, pede a biometria sozinho e uma única vez',
      (tester) async {
    FlutterSecureStorage.setMockInitialValues({
      'labcontrol_device_id': 'dispositivo-de-teste',
    });
    biometria.erro = AuthException(AuthExceptionCode.userCanceled, '');
    mudarEstado(tester, [AppLifecycleState.resumed]);

    await tester.pumpWidget(const MaterialApp(home: LoginScreen()));
    await tester.pumpAndSettle();

    expect(biometria.leituras, 1);
    expect(find.byType(TextFormField), findsNothing);

    // Fechar o pedido devolve o foco ao app e não pode gerar um novo pedido.
    mudarEstado(tester, [
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]);
    await tester.pumpAndSettle();
    expect(biometria.leituras, 1);

    // Após cancelar, é possível tentar de novo pelo botão.
    final botao = find.text('Entrar com biometria');
    await tester.ensureVisible(botao);
    await tester.tap(botao);
    await tester.pumpAndSettle();
    expect(biometria.leituras, 2);
  });

  testWidgets('em segundo plano, espera o app voltar para pedir a biometria',
      (tester) async {
    FlutterSecureStorage.setMockInitialValues({
      'labcontrol_device_id': 'dispositivo-de-teste',
    });
    biometria.erro = AuthException(AuthExceptionCode.userCanceled, '');
    mudarEstado(tester, [
      AppLifecycleState.resumed,
      AppLifecycleState.inactive,
    ]);

    await tester.pumpWidget(const MaterialApp(home: LoginScreen()));
    await tester.pumpAndSettle();
    expect(biometria.leituras, 0);

    mudarEstado(tester, [AppLifecycleState.resumed]);
    await tester.pumpAndSettle();
    expect(biometria.leituras, 1);
  });
}
