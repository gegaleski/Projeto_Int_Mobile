import 'package:flutter/material.dart';

import '../services/api_service.dart';
import 'home_screen.dart';

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _formKey = GlobalKey<FormState>();
  final _emailController = TextEditingController();
  final _senhaController = TextEditingController();

  bool _isLoading = true;
  late final AppLifecycleListener _lifecycleListener;

  bool _senhaVisivel = false;
  bool _biometriaSolicitada = false;

  // Nulo enquanto o vínculo do dispositivo ainda é verificado.
  bool? _vinculado;

  @override
  void initState() {
    super.initState();
    _lifecycleListener = AppLifecycleListener(
      onResume: _solicitarBiometriaAoAbrir,
    );
    _iniciar();
  }

  Future<void> _iniciar() async {
    await _verificarDispositivo();
    _solicitarBiometriaAoAbrir();
  }

  /// Pede a biometria automaticamente, uma única vez, ao abrir a tela.
  ///
  /// Aguarda o app estar em primeiro plano, pois o Android pode ignorar o
  /// pedido em segundo plano. Se houver cancelamento, o botão permite
  /// tentar novamente (o próprio fechamento do pedido pode gerar onResume).
  void _solicitarBiometriaAoAbrir() {
    if (!mounted || _biometriaSolicitada || _vinculado != true) return;

    if (WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      return;
    }

    _biometriaSolicitada = true;
    _entrarComBiometria();
  }

  @override
  void dispose() {
    _lifecycleListener.dispose();
    _emailController.dispose();
    _senhaController.dispose();
    super.dispose();
  }

  Future<void> _verificarDispositivo() async {
    var vinculado = false;

    try {
      vinculado = await ApiService.dispositivoVinculado();
    } catch (_) {
      // Sem acesso ao vínculo salvo, resta refazer o primeiro acesso.
    }

    if (!mounted) return;

    setState(() {
      _vinculado = vinculado;
      _isLoading = false;
    });
  }

  Future<void> _entrarComBiometria() => _autenticar(ApiService.login);

  Future<void> _primeiroAcesso() async {
    if (!_formKey.currentState!.validate()) return;

    FocusScope.of(context).unfocus();

    await _autenticar(
      () => ApiService.primeiroAcesso(
        email: _emailController.text,
        senha: _senhaController.text,
      ),
    );
  }

  Future<void> _autenticar(Future<void> Function() acao) async {
    if (_isLoading) return;

    setState(() => _isLoading = true);

    try {
      await acao();

      if (!mounted) return;

      _senhaController.clear();

      Navigator.pushReplacement(
        context,
        MaterialPageRoute(
          builder: (_) => const HomeScreen(),
        ),
      );
    } catch (e) {
      if (!mounted) return;

      _mostrarErro(e);

      // O vínculo pode ter sido desfeito, ou concluído antes de uma falha
      // ao iniciar a sessão. Exibe a etapa correspondente.
      await _verificarDispositivo();

      if (mounted && _vinculado == true) _senhaController.clear();
    }
  }

  void _mostrarErro(Object erro) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          erro.toString().replaceFirst('Exception: ', ''),
        ),
        backgroundColor: Colors.red.shade700,
      ),
    );
  }

  Widget _buildBotao({
    required VoidCallback? onPressed,
    required String texto,
    required IconData icon,
  }) {
    return SizedBox(
      height: 54,
      child: ElevatedButton.icon(
        onPressed: _isLoading ? null : onPressed,
        icon: _isLoading
            ? const SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: Colors.white,
                ),
              )
            : Icon(icon),
        label: Text(
          _isLoading ? 'Aguarde...' : texto,
          style: const TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w600,
          ),
        ),
        style: ElevatedButton.styleFrom(
          backgroundColor: const Color(0xFF2457A7),
          foregroundColor: Colors.white,
          disabledBackgroundColor: const Color(0xFF8DA6CE),
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Form(
                key: _formKey,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Center(
                      child: Image.asset(
                        'assets/images/labcontrol_logo.png',
                        width: 116,
                        height: 116,
                        fit: BoxFit.contain,
                        errorBuilder: (_, __, ___) => const Icon(
                          Icons.inventory_2_outlined,
                          size: 76,
                          color: Color(0xFF2457A7),
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                    const Text(
                      'LabControl',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 32,
                        fontWeight: FontWeight.bold,
                        color: Color(0xFF172B4D),
                      ),
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      'Gestão e controle de equipamentos laboratoriais',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 15,
                        color: Color(0xFF68758A),
                        height: 1.5,
                      ),
                    ),
                    const SizedBox(height: 36),
                    if (_vinculado == null)
                      const Center(
                        child: CircularProgressIndicator(
                          color: Color(0xFF2457A7),
                        ),
                      )
                    else ...[
                      Text(
                        _vinculado!
                            ? 'Acesse sua conta'
                            : 'Primeiro acesso',
                        style: const TextStyle(
                          fontSize: 21,
                          fontWeight: FontWeight.w600,
                          color: Color(0xFF172B4D),
                        ),
                      ),
                      const SizedBox(height: 12),
                      Text(
                        _vinculado!
                            ? 'Confirme sua identidade usando a digital ou '
                                'o reconhecimento facial deste aparelho.'
                            : 'Entre com seu e-mail e senha e confirme sua '
                                'biometria. Nos próximos acessos, você '
                                'usará somente a biometria.',
                        style: const TextStyle(
                          fontSize: 14,
                          color: Color(0xFF68758A),
                          height: 1.5,
                        ),
                      ),
                      const SizedBox(height: 24),
                      if (!_vinculado!) ...[
                        AutofillGroup(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              TextFormField(
                                controller: _emailController,
                                enabled: !_isLoading,
                                keyboardType: TextInputType.emailAddress,
                                textInputAction: TextInputAction.next,
                                autofillHints: const [AutofillHints.email],
                                autocorrect: false,
                                decoration: const InputDecoration(
                                  labelText: 'E-mail',
                                  prefixIcon: Icon(Icons.email_outlined),
                                ),
                                validator: (value) {
                                  final email = value?.trim() ?? '';

                                  if (email.isEmpty) {
                                    return 'Informe seu e-mail.';
                                  }
                                  if (!email.contains('@')) {
                                    return 'Informe um e-mail válido.';
                                  }
                                  return null;
                                },
                              ),
                              const SizedBox(height: 16),
                              TextFormField(
                                controller: _senhaController,
                                enabled: !_isLoading,
                                obscureText: !_senhaVisivel,
                                textInputAction: TextInputAction.done,
                                autofillHints: const [
                                  AutofillHints.password,
                                ],
                                autocorrect: false,
                                enableSuggestions: false,
                                onFieldSubmitted: (_) => _primeiroAcesso(),
                                decoration: InputDecoration(
                                  labelText: 'Senha',
                                  prefixIcon: const Icon(Icons.lock_outline),
                                  suffixIcon: IconButton(
                                    tooltip: _senhaVisivel
                                        ? 'Ocultar senha'
                                        : 'Mostrar senha',
                                    onPressed: () => setState(
                                      () => _senhaVisivel = !_senhaVisivel,
                                    ),
                                    icon: Icon(
                                      _senhaVisivel
                                          ? Icons.visibility_off_outlined
                                          : Icons.visibility_outlined,
                                    ),
                                  ),
                                ),
                                validator: (value) =>
                                    value == null || value.isEmpty
                                        ? 'Informe sua senha.'
                                        : null,
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 22),
                        _buildBotao(
                          onPressed: _primeiroAcesso,
                          texto: 'Entrar e ativar biometria',
                          icon: Icons.fingerprint,
                        ),
                      ] else ...[
                        Container(
                          padding: const EdgeInsets.symmetric(
                            vertical: 24,
                            horizontal: 16,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0xFFF2F6FC),
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(
                              color: const Color(0xFFE0E8F3),
                            ),
                          ),
                          child: const Column(
                            children: [
                              Icon(
                                Icons.fingerprint,
                                size: 64,
                                color: Color(0xFF2457A7),
                              ),
                              SizedBox(height: 12),
                              Text(
                                'Autenticação biométrica',
                                style: TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w600,
                                  color: Color(0xFF172B4D),
                                ),
                              ),
                              SizedBox(height: 6),
                              Text(
                                'Sua chave privada está protegida '
                                'pela segurança do dispositivo.',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontSize: 13,
                                  color: Color(0xFF68758A),
                                  height: 1.5,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 22),
                        _buildBotao(
                          onPressed: _entrarComBiometria,
                          texto: 'Entrar com biometria',
                          icon: Icons.lock_open_outlined,
                        ),
                      ],
                    ],
                    const SizedBox(height: 24),
                    const Text(
                      'LabControl • Projeto Integrador IV',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 12,
                        color: Color(0xFF8792A3),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
