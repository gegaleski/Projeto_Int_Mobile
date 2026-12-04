import 'package:flutter/material.dart';

import '../services/api_service.dart';

class ProfileScreen extends StatefulWidget {
  const ProfileScreen({super.key});

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  final _telefoneController = TextEditingController();
  late Future<Map<String, dynamic>> _perfilFuture;
  bool _telefoneCarregado = false;
  bool _salvandoTelefone = false;
  bool _redefinindoSenha = false;

  @override
  void initState() {
    super.initState();
    _perfilFuture = ApiService.getMeuPerfil();
  }

  @override
  void dispose() {
    _telefoneController.dispose();
    super.dispose();
  }

  Future<void> _salvarTelefone() async {
    setState(() => _salvandoTelefone = true);

    try {
      await ApiService.atualizarTelefone(_telefoneController.text);

      if (!mounted) return;

      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Telefone atualizado com sucesso.')),
      );
    } catch (erro) {
      if (!mounted) return;

      _mostrarErro(erro);
    } finally {
      if (mounted) setState(() => _salvandoTelefone = false);
    }
  }

  Future<void> _redefinirSenha() async {
    final novaSenha = await showDialog<String>(
      context: context,
      builder: (context) => const _RedefinirSenhaDialog(),
    );

    if (novaSenha == null || !mounted) return;

    setState(() => _redefinindoSenha = true);

    try {
      await ApiService.redefinirSenha(novaSenha);

      if (!mounted) return;

      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Senha redefinida com sucesso.')),
      );
    } catch (erro) {
      if (!mounted) return;

      _mostrarErro(erro);
    } finally {
      if (mounted) setState(() => _redefinindoSenha = false);
    }
  }

  void _mostrarErro(Object erro) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(erro.toString().replaceFirst('Exception: ', '')),
        backgroundColor: Colors.red.shade700,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Meu perfil')),
      body: FutureBuilder<Map<String, dynamic>>(
        future: _perfilFuture,
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const Center(
              child: CircularProgressIndicator(color: Color(0xFF2457A7)),
            );
          }

          if (snapshot.hasError) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text('Não foi possível carregar seus dados.'),
                    const SizedBox(height: 12),
                    FilledButton(
                      onPressed: () {
                        setState(() {
                          _perfilFuture = ApiService.getMeuPerfil();
                          _telefoneCarregado = false;
                        });
                      },
                      child: const Text('Tentar novamente'),
                    ),
                  ],
                ),
              ),
            );
          }

          final perfil = snapshot.data!;
          final perfilApiDisponivel = perfil['_perfilApiIndisponivel'] != true;
          if (!_telefoneCarregado) {
            _telefoneController.text = perfil['telefone']?.toString() ?? '';
            _telefoneCarregado = true;
          }

          final nome = perfil['nome']?.toString().trim() ?? '';
          final email = perfil['email']?.toString() ?? '';

          return ListView(
            padding: const EdgeInsets.all(20),
            children: [
              const SizedBox(height: 12),
              const CircleAvatar(
                radius: 44,
                backgroundColor: Color(0xFFE7EEFA),
                child: Icon(
                  Icons.person_outline,
                  size: 48,
                  color: Color(0xFF2457A7),
                ),
              ),
              const SizedBox(height: 16),
              Text(
                nome.isEmpty ? 'Nome não informado' : nome,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 21,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                email,
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.grey),
              ),
              const SizedBox(height: 32),
              if (!perfilApiDisponivel) ...[
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFFF4D6),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Text(
                    'A API ainda não foi atualizada para edição de perfil. '
                    'Nome e e-mail vieram da sessão; telefone e senha ficarão '
                    'disponíveis após a atualização do servidor.',
                    style: TextStyle(height: 1.4),
                  ),
                ),
                const SizedBox(height: 16),
              ],
              TextFormField(
                controller: _telefoneController,
                enabled: perfilApiDisponivel,
                keyboardType: TextInputType.phone,
                textInputAction: TextInputAction.done,
                maxLength: 30,
                decoration: const InputDecoration(
                  labelText: 'Telefone',
                  hintText: 'Digite seu telefone',
                  prefixIcon: Icon(Icons.phone_outlined),
                ),
              ),
              const SizedBox(height: 8),
              FilledButton.icon(
                onPressed: !perfilApiDisponivel || _salvandoTelefone
                    ? null
                    : _salvarTelefone,
                icon: _salvandoTelefone
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.save_outlined),
                label: Text(
                  _salvandoTelefone ? 'Salvando...' : 'Salvar telefone',
                ),
              ),
              const SizedBox(height: 28),
              const Divider(),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.lock_reset_outlined),
                title: const Text('Redefinir senha'),
                subtitle: const Text('Escolha uma nova senha para sua conta.'),
                trailing: _redefinindoSenha
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.chevron_right),
                onTap: !perfilApiDisponivel || _redefinindoSenha
                    ? null
                    : _redefinirSenha,
              ),
              const Divider(),
              const ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(Icons.info_outline),
                title: Text('Sobre o aplicativo'),
                subtitle: Text('LabControl • Projeto Integrador IV'),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _RedefinirSenhaDialog extends StatefulWidget {
  const _RedefinirSenhaDialog();

  @override
  State<_RedefinirSenhaDialog> createState() => _RedefinirSenhaDialogState();
}

class _RedefinirSenhaDialogState extends State<_RedefinirSenhaDialog> {
  final _formKey = GlobalKey<FormState>();
  final _senhaController = TextEditingController();
  final _confirmacaoController = TextEditingController();

  @override
  void dispose() {
    _senhaController.dispose();
    _confirmacaoController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Redefinir senha'),
      content: Form(
        key: _formKey,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextFormField(
              controller: _senhaController,
              obscureText: true,
              autofocus: true,
              decoration: const InputDecoration(labelText: 'Nova senha'),
              validator: (value) {
                if (value == null || value.length < 8) {
                  return 'A senha deve ter pelo menos 8 caracteres.';
                }
                return null;
              },
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _confirmacaoController,
              obscureText: true,
              decoration: const InputDecoration(
                labelText: 'Confirmar nova senha',
              ),
              validator: (value) {
                if (value != _senhaController.text) {
                  return 'As senhas não conferem.';
                }
                return null;
              },
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancelar'),
        ),
        FilledButton(
          onPressed: () {
            if (_formKey.currentState!.validate()) {
              Navigator.pop(context, _senhaController.text);
            }
          },
          child: const Text('Redefinir'),
        ),
      ],
    );
  }
}
