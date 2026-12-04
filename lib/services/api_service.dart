import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:biometric_storage/biometric_storage.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;

import '../models/movement.dart';

class VinculoInvalidoException implements Exception {
  const VinculoInvalidoException();

  @override
  String toString() => 'O vínculo deste aparelho não é mais válido. '
      'Entre com seu e-mail e senha para vinculá-lo novamente.';
}

class ApiService {
  static const String baseUrl = String.fromEnvironment(
    'API_BASE_URL',
    defaultValue: 'https://labcontrol-api.up.railway.app/api',
  );

  static const FlutterSecureStorage _storage = FlutterSecureStorage();

  static const String _accessKey = 'labcontrol_access_token';
  static const String _refreshKey = 'labcontrol_refresh_token';
  static const String _deviceIdKey = 'labcontrol_device_id';

  static const String _privateKeyStorageName = 'labcontrol_ed25519_private_key';

  static final Ed25519 _ed25519 = Ed25519();

  // StorageFileInitOptions não possui construtor const.
  static final StorageFileInitOptions _biometricOptions =
      StorageFileInitOptions(
    authenticationRequired: true,
    androidBiometricOnly: true,
    darwinBiometricOnly: true,
  );

  static Map<String, String> get _jsonHeaders => {
        'Content-Type': 'application/json',
        'Accept': 'application/json',
      };

  // ============================================================
  // AUTENTICAÇÃO E VÍNCULO DO DISPOSITIVO
  // ============================================================

  static Future<bool> biometriaDisponivel() async {
    final resultado = await BiometricStorage().canAuthenticate();

    return resultado == CanAuthenticateResponse.success;
  }

  static Future<BiometricStorageFile> _privateKeyStore() {
    return BiometricStorage().getStorage(
      _privateKeyStorageName,
      options: _biometricOptions,
      promptInfo: const PromptInfo(
        androidPromptInfo: AndroidPromptInfo(
          title: 'Autenticação LabControl',
          subtitle: 'Confirme sua identidade',
          description: 'Desbloqueie sua chave de acesso.',
          negativeButton: 'Cancelar',
        ),
        iosPromptInfo: IosPromptInfo(
          saveTitle: 'Autenticação LabControl',
          accessTitle: 'Autenticação LabControl',
        ),
      ),
    );
  }

  static Future<String> _gerarDeviceId() async {
    final random = Random.secure();

    final bytes = List<int>.generate(
      24,
      (_) => random.nextInt(256),
    );

    return base64Url.encode(bytes).replaceAll('=', '');
  }

  static Future<bool> dispositivoVinculado() async {
    final deviceId = await _storage.read(key: _deviceIdKey);

    return deviceId != null && deviceId.isNotEmpty;
  }

  static Future<void> primeiroAcesso({
    required String email,
    required String senha,
  }) async {
    await _exigirBiometria();

    final response = await _postPublico('mobile/login/password/', {
      'email': email.trim(),
      'password': senha,
    });

    if (response.statusCode != 200) {
      throw Exception(_mensagemErro(response));
    }

    final data = jsonDecode(response.body);

    if (data is! Map || data['pairing_token'] == null) {
      throw Exception('Resposta inválida ao autorizar o dispositivo.');
    }

    final (deviceId, privateKeyBytes) = await _vincularDispositivo(
      data['pairing_token'].toString(),
    );

    await _autenticarDispositivo(deviceId, privateKeyBytes);
  }

  static Future<(String, List<int>)> _vincularDispositivo(
    String pairingToken,
  ) async {
    final deviceId = await _gerarDeviceId();
    final keyPair = await _ed25519.newKeyPair();

    final List<int> privateKeyBytes;
    final List<int> publicKeyBytes;

    try {
      privateKeyBytes = List<int>.of(await keyPair.extractPrivateKeyBytes());
      publicKeyBytes = (await keyPair.extractPublicKey()).bytes;
    } finally {
      keyPair.destroy();
    }

    if (privateKeyBytes.length != 32 || publicKeyBytes.length != 32) {
      throw Exception('Não foi possível gerar as chaves do dispositivo.');
    }

    // A chave privada fica protegida pelo armazenamento biométrico.
    await _comBiometria(
      (store) => store.write(jsonEncode(privateKeyBytes)),
    );

    // O backend recebe somente a chave pública.
    final response = await _postPublico('mobile/device/register/', {
      'pairing_token': pairingToken,
      'device_id': deviceId,
      'nome': 'LabControl Mobile',
      'public_key': base64Encode(publicKeyBytes),
    });

    if (response.statusCode != 201) {
      throw Exception(_mensagemErro(response));
    }

    await _storage.write(key: _deviceIdKey, value: deviceId);

    return (deviceId, privateKeyBytes);
  }

  static Future<void> login() async {
    final deviceId = await _storage.read(key: _deviceIdKey);

    if (deviceId == null || deviceId.isEmpty) {
      throw const VinculoInvalidoException();
    }

    await _exigirBiometria();

    final privateKeyBytes = await _lerChavePrivada();

    if (privateKeyBytes == null) {
      await _removerVinculoLocal();
      throw const VinculoInvalidoException();
    }

    await _autenticarDispositivo(deviceId, privateKeyBytes);
  }

  static Future<void> _exigirBiometria() async {
    if (!await biometriaDisponivel()) {
      throw Exception(
        'Cadastre uma digital ou reconhecimento facial nas configurações '
        'do aparelho para acessar o LabControl.',
      );
    }
  }

  static Future<T> _comBiometria<T>(
    Future<T> Function(BiometricStorageFile store) operacao,
  ) async {
    try {
      return await operacao(await _privateKeyStore());
    } on AuthException catch (e) {
      if (_chaveIlegivel(e)) rethrow;

      throw Exception(
        e.code == AuthExceptionCode.userCanceled ||
                e.code == AuthExceptionCode.canceled
            ? 'Autenticação biométrica cancelada.'
            : 'Não foi possível confirmar sua biometria. Tente novamente.',
      );
    } on PlatformException {
      throw Exception(
        'Não foi possível usar a biometria deste aparelho. Verifique se há '
        'uma digital ou reconhecimento facial seguro cadastrado.',
      );
    }
  }

  static bool _chaveIlegivel(AuthException e) =>
      e.code == AuthExceptionCode.unknown &&
      e.message.startsWith('Unexpected authentication error');

  static Future<List<int>?> _lerChavePrivada() async {
    try {
      final conteudo = await _comBiometria((store) => store.read());

      if (conteudo == null || conteudo.isEmpty) return null;

      final bytes = (jsonDecode(conteudo) as List).cast<int>().toList();

      return bytes.length == 32 ? bytes : null;
    } on AuthException {
      return null;
    } on FormatException {
      return null;
    } on TypeError {
      return null;
    }
  }

  static Future<void> _removerVinculoLocal() async {
    await logout();
    await _storage.delete(key: _deviceIdKey);

    try {
      await (await _privateKeyStore()).delete();
    } catch (_) {}
  }

  static Future<void> _autenticarDispositivo(
    String deviceId,
    List<int> privateKeyBytes,
  ) async {
    final challengeResponse = await _postPublico('mobile/login/challenge/', {
      'device_id': deviceId,
    });

    await _validarRespostaLogin(challengeResponse);

    final challengeData = jsonDecode(challengeResponse.body);

    if (challengeData is! Map || challengeData['challenge'] == null) {
      throw Exception('Resposta inválida ao solicitar desafio.');
    }

    final challenge = challengeData['challenge'].toString();
    final keyPair = await _ed25519.newKeyPairFromSeed(privateKeyBytes);

    final Signature assinatura;

    try {
      // Assina exatamente a mensagem esperada pelo backend:
      // challenge:device_id
      assinatura = await _ed25519.signString(
        '$challenge:$deviceId',
        keyPair: keyPair,
      );
    } finally {
      keyPair.destroy();
    }

    final verifyResponse = await _postPublico('mobile/login/verify/', {
      'challenge': challenge,
      'device_id': deviceId,
      'signature': base64Encode(assinatura.bytes),
    });

    await _validarRespostaLogin(verifyResponse);

    final data = jsonDecode(verifyResponse.body);

    if (data is! Map || data['access'] == null || data['refresh'] == null) {
      throw Exception('Resposta de autenticação inválida.');
    }

    // JWTs somente são armazenados após a validação do backend.
    await _storage.write(
      key: _accessKey,
      value: data['access'].toString(),
    );

    await _storage.write(
      key: _refreshKey,
      value: data['refresh'].toString(),
    );
  }

  static Future<void> _validarRespostaLogin(http.Response response) async {
    if (response.statusCode == 200) return;

    if (_campoErro(response, 'code') == 'device_relink_required') {
      await _removerVinculoLocal();
      throw const VinculoInvalidoException();
    }

    throw Exception(_mensagemErro(response));
  }

  static Future<http.Response> _postPublico(
    String rota,
    Map<String, dynamic> body,
  ) async {
    try {
      return await http
          .post(
            Uri.parse('$baseUrl/$rota'),
            headers: _jsonHeaders,
            body: jsonEncode(body),
          )
          .timeout(const Duration(seconds: 15));
    } on TimeoutException {
      throw Exception('O servidor demorou para responder. Tente novamente.');
    } on http.ClientException {
      throw Exception(
        'Não foi possível conectar ao servidor. Verifique sua conexão.',
      );
    }
  }

  static String? _campoErro(http.Response response, String campo) {
    try {
      final data = jsonDecode(response.body);

      return data is Map ? data[campo]?.toString() : null;
    } on FormatException {
      return null;
    }
  }

  static String? _primeiroErroDeValidacao(http.Response response) {
    try {
      final data = jsonDecode(response.body);

      if (data is! Map) return null;

      for (final entrada in data.entries) {
        if (entrada.key == 'detail' || entrada.key == 'message') continue;

        final erro = entrada.value;
        if (erro is List && erro.isNotEmpty) {
          return erro.first.toString();
        }
        if (erro is String) return erro;
      }

      return null;
    } on FormatException {
      return null;
    }
  }

  static String _mensagemErro(http.Response response) {
    if (response.statusCode == 429) {
      return 'Muitas tentativas. Aguarde e tente novamente mais tarde.';
    }

    return _campoErro(response, 'detail') ??
        _campoErro(response, 'message') ??
        _primeiroErroDeValidacao(response) ??
        'Falha na comunicação com o servidor. HTTP ${response.statusCode}.';
  }

  static Future<void> logout() async {
    await _storage.delete(key: _accessKey);
    await _storage.delete(key: _refreshKey);
  }

  // Não restaura JWT automaticamente ao iniciar o aplicativo.
  // Cada nova inicialização exige autenticação biométrica.
  static Future<bool> restaurarSessao() async {
    await logout();
    return false;
  }

  // ============================================================
  // TOKENS E REQUISIÇÕES AUTENTICADAS
  // ============================================================

  static Future<String?> _accessToken() {
    return _storage.read(key: _accessKey);
  }

  static Future<Map<String, String>> _authHeaders() async {
    final token = await _accessToken();

    if (token == null || token.isEmpty) {
      throw Exception('Sessão expirada. Faça login novamente.');
    }

    return {
      ..._jsonHeaders,
      'Authorization': 'Bearer $token',
    };
  }

  static Future<bool> _refreshAccessToken() async {
    final refresh = await _storage.read(key: _refreshKey);

    if (refresh == null || refresh.isEmpty) return false;

    try {
      final response = await http
          .post(
            Uri.parse('$baseUrl/token/refresh/'),
            headers: _jsonHeaders,
            body: jsonEncode({'refresh': refresh}),
          )
          .timeout(const Duration(seconds: 15));

      if (response.statusCode != 200) return false;

      final data = jsonDecode(response.body);

      if (data is! Map || data['access'] == null) return false;

      await _storage.write(
        key: _accessKey,
        value: data['access'].toString(),
      );

      return true;
    } catch (_) {
      return false;
    }
  }

  static Future<http.Response> _authorizedRequest(
    Future<http.Response> Function(Map<String, String> headers) request,
  ) async {
    var response = await request(await _authHeaders());

    if (response.statusCode == 401) {
      final refreshed = await _refreshAccessToken();

      if (refreshed) {
        response = await request(await _authHeaders());
      } else {
        await logout();

        throw Exception('Sua sessão expirou. Entre novamente.');
      }
    }

    return response;
  }

  static Future<http.Response> _authorizedGet(String url) {
    return _authorizedRequest(
      (headers) => http
          .get(Uri.parse(url), headers: headers)
          .timeout(const Duration(seconds: 15)),
    );
  }

  static Future<http.Response> _authorizedPost(
    String url,
    Map<String, dynamic> body,
  ) {
    return _authorizedRequest(
      (headers) => http
          .post(
            Uri.parse(url),
            headers: headers,
            body: jsonEncode(body),
          )
          .timeout(const Duration(seconds: 15)),
    );
  }

  static Future<http.Response> _authorizedPatch(
    String url,
    Map<String, dynamic> body,
  ) {
    return _authorizedRequest(
      (headers) => http
          .patch(
            Uri.parse(url),
            headers: headers,
            body: jsonEncode(body),
          )
          .timeout(const Duration(seconds: 15)),
    );
  }

  static Future<Map<String, dynamic>> getMeuPerfil() async {
    final response = await _authorizedGet('$baseUrl/perfil/');

    if (response.statusCode == 404) {
      final token = await _accessToken();
      final parts = token?.split('.');

      if (parts != null && parts.length == 3) {
        try {
          final payload = jsonDecode(
            utf8.decode(
              base64Url.decode(base64Url.normalize(parts[1])),
            ),
          );

          if (payload is Map &&
              (payload['nome']?.toString().isNotEmpty == true ||
                  payload['email']?.toString().isNotEmpty == true)) {
            return {
              'nome': payload['nome']?.toString() ?? '',
              'email': payload['email']?.toString() ?? '',
              'telefone': '',
              '_perfilApiIndisponivel': true,
            };
          }
        } on FormatException {
          // A resposta de erro da API continua sendo exibida abaixo.
        }
      }
    }

    if (response.statusCode != 200) {
      throw Exception(
        'Não foi possível carregar o perfil: ${_mensagemErro(response)}',
      );
    }

    final data = jsonDecode(response.body);

    if (data is Map<String, dynamic>) return data;

    throw Exception('Formato inesperado na resposta do perfil.');
  }

  static Future<void> atualizarTelefone(String telefone) async {
    final response = await _authorizedPatch(
      '$baseUrl/perfil/',
      {'telefone': telefone.trim()},
    );

    if (response.statusCode != 200) {
      throw Exception(
        'Não foi possível atualizar o telefone: ${_mensagemErro(response)}',
      );
    }
  }

  static Future<void> redefinirSenha(String novaSenha) async {
    final response = await _authorizedPost(
      '$baseUrl/perfil/senha/',
      {'nova_senha': novaSenha},
    );

    if (response.statusCode != 200) {
      throw Exception(
        'Não foi possível redefinir a senha: ${_mensagemErro(response)}',
      );
    }
  }

  // ============================================================
  // EQUIPAMENTOS
  // ============================================================

  static Future<List<dynamic>> getEquipamentos() async {
    final response = await _authorizedGet('$baseUrl/equipamentos/');

    if (response.statusCode == 200) {
      final data = jsonDecode(response.body);

      if (data is List) return data;

      throw Exception('Formato inesperado na resposta dos equipamentos.');
    }

    throw Exception(
      'Erro ao buscar equipamentos: HTTP ${response.statusCode}',
    );
  }

  static Future<Map<String, dynamic>> criarEquipamento({
    required String codigoPatrimonial,
    required String nome,
    required String localizacao,
    String status = 'DISPONIVEL',
    String numeroSerie = '',
    String descricao = '',
  }) async {
    if (codigoPatrimonial.trim().isEmpty) {
      throw Exception('Informe o código patrimonial.');
    }

    if (nome.trim().isEmpty) {
      throw Exception('Informe o nome do equipamento.');
    }

    if (localizacao.trim().isEmpty) {
      throw Exception('Informe a localização do equipamento.');
    }

    const statusPermitidos = {
      'DISPONIVEL',
      'EM_USO',
      'EM_MANUTENCAO',
      'INATIVO',
    };

    if (!statusPermitidos.contains(status)) {
      throw Exception('Status de equipamento inválido.');
    }

    final response = await _authorizedPost(
      '$baseUrl/equipamentos/',
      {
        'codigo_patrimonial': codigoPatrimonial.trim(),
        'nome': nome.trim(),
        'localizacao': localizacao.trim(),
        'status': status,
        'numero_serie': numeroSerie.trim(),
        'descricao': descricao.trim(),
      },
    );

    if (response.statusCode == 201) {
      final data = jsonDecode(response.body);

      if (data is Map<String, dynamic>) return data;

      throw Exception('Resposta inesperada ao cadastrar equipamento.');
    }

    if (response.statusCode == 400) {
      throw Exception(
        'Dados inválidos ou código patrimonial já cadastrado: '
        '${response.body}',
      );
    }

    throw Exception(
      'Não foi possível cadastrar o equipamento. '
      'HTTP ${response.statusCode}: ${response.body}',
    );
  }

  // ============================================================
  // MOVIMENTAÇÕES
  // ============================================================

  static Future<void> registrarMovimentacao({
    required String codigoEquipamento,
    required String tipo,
    required String origem,
    required String destino,
    required String responsavel,
    required String descricao,
    String? novoStatus,
  }) async {
    final equipamentos = await getEquipamentos();

    final equipamento = equipamentos.firstWhere(
      (item) => item['codigo_patrimonial'].toString() == codigoEquipamento,
      orElse: () => throw Exception(
        'Equipamento $codigoEquipamento não encontrado no Django.',
      ),
    );

    const tipos = {
      'Transferência': 'TRANSFERENCIA',
      'Envio para manutenção': 'ENVIO_MANUTENCAO',
      'Retorno de manutenção': 'RETORNO_MANUTENCAO',
    };

    final tipoApi = tipos[tipo];

    if (tipoApi == null) {
      throw Exception('Tipo de movimentação inválido.');
    }

    final body = <String, dynamic>{
      'equipamento': equipamento['id'],
      'tipo': tipoApi,
      'origem': origem,
      'destino': destino,
      'responsavel': responsavel,
      'descricao': descricao,
    };

    if (tipoApi == 'TRANSFERENCIA') {
      if (novoStatus == null || novoStatus.isEmpty) {
        throw Exception('Selecione o novo status do equipamento.');
      }

      body['novo_status'] = novoStatus;
    }

    final response = await _authorizedPost(
      '$baseUrl/movimentacoes/',
      body,
    );

    if (response.statusCode != 201) {
      throw Exception(
        'Não foi possível salvar a movimentação. '
        'HTTP ${response.statusCode}: ${response.body}',
      );
    }
  }

  static Future<List<Movement>> getMovimentacoes() async {
    final resultados = await Future.wait([
      _authorizedGet('$baseUrl/movimentacoes/'),
      getEquipamentos(),
    ]);

    final response = resultados[0] as http.Response;
    final equipamentos = resultados[1] as List<dynamic>;

    if (response.statusCode != 200) {
      throw Exception(
        'Erro ao buscar movimentações: HTTP ${response.statusCode}',
      );
    }

    final data = jsonDecode(response.body);

    if (data is! List) {
      throw Exception('Formato inesperado na resposta das movimentações.');
    }

    final codigosPorId = <String, String>{};

    for (final equipamento in equipamentos) {
      codigosPorId[equipamento['id'].toString()] =
          equipamento['codigo_patrimonial'].toString();
    }

    const tipos = {
      'TRANSFERENCIA': 'Transferência',
      'ENVIO_MANUTENCAO': 'Envio para manutenção',
      'RETORNO_MANUTENCAO': 'Retorno de manutenção',
    };

    final movimentacoes = data.map<Movement>((item) {
      final equipamentoId = item['equipamento'].toString();
      final codigo = codigosPorId[equipamentoId];

      if (codigo == null) {
        throw Exception('Equipamento da movimentação não encontrado.');
      }

      return Movement(
        assetCode: codigo,
        type: tipos[item['tipo']] ?? item['tipo'].toString(),
        origin: item['origem']?.toString() ?? '',
        destination: item['destino']?.toString() ?? '',
        responsible: item['responsavel']?.toString() ?? '',
        description: item['descricao']?.toString() ?? '',
        date: DateTime.parse(
          item['data_movimentacao'].toString(),
        ).toLocal(),
      );
    }).toList();

    movimentacoes.sort((a, b) => b.date.compareTo(a.date));

    return movimentacoes;
  }

  // ============================================================
  // ORDENS DE SERVIÇO
  // ============================================================

  static Future<List<dynamic>> getOrdensServico() async {
    final response = await _authorizedGet('$baseUrl/ordens-servico/');

    if (response.statusCode == 200) {
      final data = jsonDecode(response.body);

      if (data is List) return data;

      throw Exception(
        'Formato inesperado na resposta das ordens de serviço.',
      );
    }

    throw Exception(
      'Erro ao buscar ordens de serviço: HTTP ${response.statusCode}',
    );
  }

  static Future<void> criarOrdemServico({
    required String codigoEquipamento,
    required String titulo,
    required String descricao,
    required String prioridade,
    required String responsavel,
  }) async {
    final equipamentos = await getEquipamentos();

    final equipamento = equipamentos.firstWhere(
      (item) => item['codigo_patrimonial'].toString() == codigoEquipamento,
      orElse: () => throw Exception(
        'Equipamento $codigoEquipamento não encontrado no Django.',
      ),
    );

    final response = await _authorizedPost(
      '$baseUrl/ordens-servico/',
      {
        'equipamento': equipamento['id'],
        'titulo': titulo,
        'descricao': descricao,
        'prioridade': prioridade,
        'responsavel': responsavel,
        'status': 'ABERTA',
      },
    );

    if (response.statusCode != 201) {
      throw Exception(
        'Não foi possível criar a ordem de serviço. '
        'HTTP ${response.statusCode}: ${response.body}',
      );
    }
  }

  static Future<void> atualizarStatusOrdemServico({
    required int ordemId,
    required String status,
  }) async {
    const statusPermitidos = {
      'ABERTA',
      'EM_ANDAMENTO',
      'CONCLUIDA',
      'CANCELADA',
    };

    if (!statusPermitidos.contains(status)) {
      throw Exception('Status de ordem de serviço inválido.');
    }

    final response = await _authorizedPatch(
      '$baseUrl/ordens-servico/$ordemId/',
      {'status': status},
    );

    if (response.statusCode != 200) {
      throw Exception(
        'Não foi possível atualizar a ordem de serviço. '
        'HTTP ${response.statusCode}: ${response.body}',
      );
    }
  }
}
