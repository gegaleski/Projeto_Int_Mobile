import 'dart:convert';
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../services/api_service.dart';
import 'asset_details_screen.dart';
import 'register_equipment_screen.dart';

class ScannerScreen extends StatefulWidget {
  const ScannerScreen({super.key});

  @override
  State<ScannerScreen> createState() => _ScannerScreenState();
}

class _ScannerScreenState extends State<ScannerScreen>
    with SingleTickerProviderStateMixin {
  final MobileScannerController _controller = MobileScannerController();
  late final AnimationController _modelAnimationController =
      AnimationController(
    vsync: this,
    duration: const Duration(seconds: 5),
  )..repeat();

  bool _processing = false;
  Map<String, dynamic>? _arEquipment;
  List<Offset> _qrCorners = const [];
  Size _qrImageSize = Size.zero;
  Timer? _markerTimeout;
  DateTime _lastTrackingUpdate = DateTime.fromMillisecondsSinceEpoch(0);

  static const Map<String, List<String>> _fieldAliases = {
    'codigo_patrimonial': [
      'codigo_patrimonial',
      'codigoPatrimonial',
      'patrimonial_code',
      'asset_code',
      'assetCode',
      'codigo',
      'code',
      'tag',
      'id_ativo',
    ],
    'nome': [
      'nome',
      'name',
      'nome_equipamento',
      'equipment_name',
      'equipmentName',
      'asset_name',
    ],
    'numero_serie': [
      'numero_serie',
      'numeroSerie',
      'serial_number',
      'serialNumber',
      'serial',
    ],
    'localizacao': [
      'localizacao',
      'localização',
      'location',
      'local',
      'localizacao_atual',
      'current_location',
    ],
    'status': [
      'status',
      'situacao',
      'situação',
      'state',
    ],
    'descricao': [
      'descricao',
      'descrição',
      'description',
      'detalhes',
    ],
  };

  // Normaliza nomes como serialNumber, serial_number e
  // "Número de Série" para facilitar a identificação dos campos.
  String _normalizeKey(String key) {
    return key
        .trim()
        .replaceAllMapped(
          RegExp(r'([a-z0-9])([A-Z])'),
          (match) => '${match[1]}_${match[2]}',
        )
        .toLowerCase()
        .replaceAll(RegExp(r'[\s-]+'), '_');
  }

  Map<String, dynamic> _normalizePayload(Map<dynamic, dynamic> source) {
    final result = <String, dynamic>{};

    for (final canonicalKey in _fieldAliases.keys) {
      final aliases = _fieldAliases[canonicalKey]!.map(_normalizeKey).toSet();

      for (final entry in source.entries) {
        final sourceKey = _normalizeKey(entry.key.toString());

        if (aliases.contains(sourceKey)) {
          final value = entry.value;

          if (value != null &&
              value is! Map &&
              value is! List &&
              value.toString().trim().isNotEmpty) {
            result[canonicalKey] = value.toString().trim();
            break;
          }
        }
      }
    }

    return result;
  }

  // Interpreta QR Codes que contêm campos no formato:
  // code: LAB-2026-0148
  // name: Dell OptiPlex 7010
  // serialNumber: DELL-DEMO-0148
  Map<String, dynamic>? _parseKeyValueText(String raw) {
    final parsed = <String, dynamic>{};

    for (final line in raw.split(RegExp(r'\r?\n'))) {
      final trimmedLine = line.trim();

      if (trimmedLine.isEmpty) continue;

      // Divide somente no primeiro ":" para preservar os demais
      // dois-pontos que possam existir no valor.
      final separatorIndex = trimmedLine.indexOf(':');

      if (separatorIndex <= 0) continue;

      final key = trimmedLine.substring(0, separatorIndex).trim();
      final value = trimmedLine.substring(separatorIndex + 1).trim();

      if (key.isEmpty || value.isEmpty) continue;

      parsed[key] = value;
    }

    if (parsed.isEmpty) return null;

    final normalized = _normalizePayload(parsed);

    // Evita interpretar uma frase qualquer com ":" como
    // dados de equipamento.
    if (normalized.isEmpty) return null;

    return {
      ...normalized,
      '_conteudo_original': raw,
    };
  }

  Map<String, dynamic> _parseQrContent(String rawValue) {
    final raw = rawValue.trim();

    // 1. Formato JSON.
    try {
      final decoded = jsonDecode(raw);

      if (decoded is Map) {
        return {
          ..._normalizePayload(decoded),
          '_conteudo_original': raw,
        };
      }
    } catch (_) {
      // Não é JSON. Tenta os próximos formatos.
    }

    // 2. Formato URL.
    final uri = Uri.tryParse(raw);

    if (uri != null &&
        (uri.hasScheme || raw.startsWith('?') || raw.contains('='))) {
      final queryData = <String, dynamic>{};

      for (final entry in uri.queryParametersAll.entries) {
        if (entry.value.isNotEmpty) {
          queryData[entry.key] = entry.value.first;
        }
      }

      final parsedQuery = _normalizePayload(queryData);

      if (parsedQuery.isNotEmpty) {
        return {
          ...parsedQuery,
          '_conteudo_original': raw,
        };
      }

      // URL terminando com o código patrimonial.
      if (uri.hasScheme && (uri.scheme == 'http' || uri.scheme == 'https')) {
        final segments = uri.pathSegments
            .where((segment) => segment.trim().isNotEmpty)
            .toList();

        if (segments.isNotEmpty) {
          final lastSegment = Uri.decodeComponent(segments.last);

          return {
            'codigo_patrimonial': lastSegment,
            '_conteudo_original': raw,
          };
        }
      }
    }

    // 3. Texto com pares chave: valor.
    // Esta é a correção principal para o QR Code atual.
    final keyValuePayload = _parseKeyValueText(raw);

    if (keyValuePayload != null) {
      return keyValuePayload;
    }

    // 4. Texto simples: considera o conteúdo como código patrimonial.
    return {
      'codigo_patrimonial': raw,
      '_conteudo_original': raw,
    };
  }

  String _getEquipmentCode(Map<String, dynamic> data) {
    return data['codigo_patrimonial']?.toString().trim() ?? '';
  }

  Future<Map<String, dynamic>?> _findExistingEquipment(
    String code,
  ) async {
    if (code.trim().isEmpty) return null;

    final equipments = await ApiService.getEquipamentos();

    for (final item in equipments) {
      if (item is! Map) continue;

      final existingCode = item['codigo_patrimonial']?.toString().trim();

      if (existingCode != null &&
          existingCode.toLowerCase() == code.trim().toLowerCase()) {
        return Map<String, dynamic>.from(item);
      }
    }

    return null;
  }

  bool _hasRequiredRegistrationData(Map<String, dynamic> data) {
    return _getEquipmentCode(data).isNotEmpty &&
        (data['nome']?.toString().trim().isNotEmpty ?? false) &&
        (data['localizacao']?.toString().trim().isNotEmpty ?? false);
  }

  Future<void> _onDetect(BarcodeCapture capture) async {
    if (_arEquipment != null) {
      _trackEquipment(capture);
      return;
    }

    if (_processing) return;

    Barcode? detectedBarcode;

    for (final barcode in capture.barcodes) {
      final value = barcode.rawValue;

      if (value != null && value.trim().isNotEmpty) {
        detectedBarcode = barcode;
        break;
      }
    }

    if (detectedBarcode == null) return;

    _processing = true;

    try {
      if (!mounted) return;

      await _handleQrContent(
        detectedBarcode.rawValue!.trim(),
        detectedBarcode,
        capture.size,
      );
    } catch (error) {
      if (mounted) {
        final message = error.toString().replaceFirst('Exception: ', '');

        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Não foi possível processar o QR Code: $message'),
            backgroundColor: Colors.red.shade700,
            duration: const Duration(seconds: 5),
          ),
        );
      }
    } finally {
      _processing = false;
    }
  }

  void _trackEquipment(BarcodeCapture capture) {
    final equipment = _arEquipment!;
    final equipmentCode = _getEquipmentCode(equipment).toLowerCase();

    Barcode? barcode;
    for (final candidate in capture.barcodes) {
      final rawValue = candidate.rawValue;
      if (rawValue == null || rawValue.trim().isEmpty) continue;

      final code = _getEquipmentCode(_parseQrContent(rawValue)).toLowerCase();
      if (code == equipmentCode) {
        barcode = candidate;
        break;
      }
    }

    if (barcode == null || barcode.corners.length != 4) return;

    final now = DateTime.now();
    if (now.difference(_lastTrackingUpdate).inMilliseconds < 33) return;
    _lastTrackingUpdate = now;

    final imageSize =
        capture.size.isEmpty ? _controller.value.size : capture.size;
    if (imageSize.isEmpty) return;

    _markerTimeout?.cancel();
    setState(() {
      _qrCorners = List<Offset>.of(barcode!.corners);
      _qrImageSize = imageSize;
    });

    _markerTimeout = Timer(const Duration(milliseconds: 600), () {
      if (mounted) setState(() => _qrCorners = const []);
    });
  }

  Future<void> _handleQrContent(
    String rawValue,
    Barcode barcode,
    Size captureSize,
  ) async {
    final payload = _parseQrContent(rawValue);
    final code = _getEquipmentCode(payload);

    // Primeiro verifica automaticamente se o equipamento já existe na API Django.
    if (code.isNotEmpty) {
      final existing = await _findExistingEquipment(code);

      if (!mounted) return;

      if (existing != null) {
        final imageSize =
            captureSize.isEmpty ? _controller.value.size : captureSize;
        _markerTimeout?.cancel();
        setState(() {
          _arEquipment = existing;
          _qrCorners = List<Offset>.of(barcode.corners);
          _qrImageSize = imageSize;
        });
        if (barcode.corners.length == 4) {
          _markerTimeout = Timer(const Duration(milliseconds: 600), () {
            if (mounted) setState(() => _qrCorners = const []);
          });
        }
        return;
      }
    }

    if (!mounted) return;

    // Equipamento novo com os campos obrigatórios identificados.
    if (_hasRequiredRegistrationData(payload)) {
      await _openRegistration(payload);
      return;
    }

    // QR Code desconhecido ou com informações incompletas.
    await _showUnknownQrDialog(rawValue, payload);
  }

  void _clearArEquipment() {
    _markerTimeout?.cancel();
    setState(() {
      _arEquipment = null;
      _qrCorners = const [];
      _qrImageSize = Size.zero;
    });
  }

  Future<void> _openAssetDetails() async {
    final equipment = _arEquipment;
    if (equipment == null) return;

    _clearArEquipment();
    await _controller.stop();
    if (!mounted) return;

    try {
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => AssetDetailsScreen(
            assetCode: _getEquipmentCode(equipment),
          ),
        ),
      );
    } finally {
      if (mounted) await _controller.start();
    }
  }

  Future<void> _openRegistration(Map<String, dynamic> data) async {
    await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => RegisterEquipmentScreen(
          initialData: data,
        ),
      ),
    );
  }

  Future<void> _showUnknownQrDialog(
    String rawValue,
    Map<String, dynamic> payload,
  ) async {
    if (!mounted) return;

    final code = _getEquipmentCode(payload);
    final hasSomeEquipmentData = payload.keys.any(
      (key) => !key.startsWith('_'),
    );

    final registerData = Map<String, dynamic>.from(payload);
    registerData['_conteudo_original'] = rawValue;

    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          title: const Row(
            children: [
              Icon(
                Icons.qr_code_2,
                color: Color(0xFF2457A7),
              ),
              SizedBox(width: 10),
              Expanded(
                child: Text('QR Code não identificado'),
              ),
            ],
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Não encontramos um equipamento cadastrado com '
                  'esse conteúdo ou os dados estão incompletos.',
                ),
                const SizedBox(height: 16),
                const Text(
                  'Conteúdo lido:',
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 6),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: const Color(0xFFF1F4F8),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: SelectableText(
                    rawValue,
                    style: const TextStyle(fontSize: 13),
                  ),
                ),
                const SizedBox(height: 12),
                const Text(
                  'Confira os dados e inicie o cadastro. '
                  'Nenhum equipamento será criado automaticamente.',
                  style: TextStyle(
                    color: Color(0xFF68758A),
                    fontSize: 13,
                    height: 1.4,
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Fechar'),
            ),
            FilledButton.icon(
              onPressed: () {
                Navigator.pop(dialogContext);

                final data = Map<String, dynamic>.from(registerData);

                if (code.isEmpty && !hasSomeEquipmentData) {
                  data.clear();
                }

                Navigator.push<bool>(
                  context,
                  MaterialPageRoute(
                    builder: (_) => RegisterEquipmentScreen(
                      initialData: data.isEmpty ? null : data,
                    ),
                  ),
                );
              },
              icon: const Icon(Icons.add),
              label: const Text('Cadastrar'),
            ),
          ],
        );
      },
    );
  }

  @override
  void dispose() {
    _markerTimeout?.cancel();
    _modelAnimationController.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Identificar equipamento'),
        actions: [
          IconButton(
            onPressed: () => _controller.toggleTorch(),
            icon: const Icon(Icons.flash_on),
            tooltip: 'Ligar ou desligar o flash',
          ),
          IconButton(
            onPressed: () => _controller.switchCamera(),
            icon: const Icon(Icons.cameraswitch),
            tooltip: 'Trocar câmera',
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: Stack(
              alignment: Alignment.center,
              children: [
                MobileScanner(
                  controller: _controller,
                  onDetect: _onDetect,
                ),
                if (_arEquipment case final equipment?)
                  Positioned.fill(
                    child: _ArEquipmentOverlay(
                      equipment: equipment,
                      qrCorners: _qrCorners,
                      imageSize: _qrImageSize,
                      animation: _modelAnimationController,
                      onDismiss: _clearArEquipment,
                      onOpenDetails: _openAssetDetails,
                    ),
                  ),
                if (_arEquipment == null)
                  IgnorePointer(
                    child: Container(
                      width: 250,
                      height: 250,
                      decoration: BoxDecoration(
                        border: Border.all(
                          color: Colors.white,
                          width: 3,
                        ),
                        borderRadius: BorderRadius.circular(20),
                      ),
                    ),
                  ),
                if (_arEquipment == null)
                  Positioned(
                    bottom: 30,
                    left: 24,
                    right: 24,
                    child: Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.65),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: const Text(
                        'Posicione o QR Code dentro da área '
                        'delimitada para identificar ou cadastrar um ativo.',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 14,
                        ),
                      ),
                    ),
                  )
                else
                  const Positioned(
                    top: 20,
                    left: 20,
                    child: Chip(
                      avatar: Icon(
                        Icons.view_in_ar,
                        color: Color(0xFF16A36A),
                        size: 18,
                      ),
                      label: Text(
                        'QR Code encontrado',
                        style: TextStyle(fontSize: 12),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ArEquipmentOverlay extends StatelessWidget {
  final Map<String, dynamic> equipment;
  final List<Offset> qrCorners;
  final Size imageSize;
  final Animation<double> animation;
  final VoidCallback onDismiss;
  final VoidCallback onOpenDetails;

  const _ArEquipmentOverlay({
    required this.equipment,
    required this.qrCorners,
    required this.imageSize,
    required this.animation,
    required this.onDismiss,
    required this.onOpenDetails,
  });

  @override
  Widget build(BuildContext context) {
    final status = equipment['status']?.toString() ?? '';
    final color = _statusColor(status);

    return LayoutBuilder(
      builder: (context, constraints) {
        final viewSize = constraints.biggest;
        final mappedCorners = _mapCorners(qrCorners, imageSize, viewSize);
        final bounds = mappedCorners.length == 4
            ? _boundsFor(mappedCorners)
            : Rect.fromCenter(
                center: viewSize.center(Offset.zero),
                width: 180,
                height: 180,
              );
        final cardWidth = (viewSize.width - 32).clamp(0.0, 360.0).toDouble();
        final modelWidth = (bounds.width * 1.8).clamp(140.0, 240.0);
        final modelHeight = modelWidth * 0.76;
        final modelLeft = (bounds.center.dx - modelWidth / 2)
            .clamp(8.0, viewSize.width - modelWidth - 8)
            .toDouble();
        final modelTop = (bounds.top - modelHeight * 0.58)
            .clamp(0.0, viewSize.height - modelHeight)
            .toDouble();
        final cardLeft = (viewSize.width - cardWidth) / 2;
        final cardBottom = MediaQuery.paddingOf(context).bottom + 84;

        return Stack(
          children: [
            if (mappedCorners.length == 4)
              Positioned.fill(
                child: IgnorePointer(
                  child: CustomPaint(
                    painter: _TrackedQrPainter(
                      corners: mappedCorners,
                      color: color,
                    ),
                  ),
                ),
              ),
            Positioned(
              left: modelLeft,
              top: modelTop,
              width: modelWidth,
              height: modelHeight,
              child: IgnorePointer(
                child: AnimatedBuilder(
                  animation: animation,
                  builder: (context, child) => CustomPaint(
                    painter: _EquipmentModelPainter(
                      equipmentName: equipment['nome']?.toString() ?? '',
                      description: equipment['descricao']?.toString() ?? '',
                      statusColor: color,
                      animation: animation.value,
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              left: cardLeft,
              bottom: cardBottom,
              width: cardWidth,
              child: _EquipmentArCard(
                equipment: equipment,
                color: color,
                onDismiss: onDismiss,
                onOpenDetails: onOpenDetails,
              ),
            ),
          ],
        );
      },
    );
  }

  List<Offset> _mapCorners(
    List<Offset> corners,
    Size sourceSize,
    Size viewSize,
  ) {
    if (corners.length != 4 || sourceSize.isEmpty) return const [];

    final scale = (viewSize.width / sourceSize.width)
                .compareTo(viewSize.height / sourceSize.height) >=
            0
        ? viewSize.width / sourceSize.width
        : viewSize.height / sourceSize.height;
    final horizontalCrop = (sourceSize.width * scale - viewSize.width) / 2;
    final verticalCrop = (sourceSize.height * scale - viewSize.height) / 2;

    return corners
        .map(
          (point) => Offset(
            point.dx * scale - horizontalCrop,
            point.dy * scale - verticalCrop,
          ),
        )
        .toList();
  }

  Rect _boundsFor(List<Offset> corners) {
    final xs = corners.map((point) => point.dx);
    final ys = corners.map((point) => point.dy);
    return Rect.fromLTRB(
      xs.reduce((a, b) => a < b ? a : b),
      ys.reduce((a, b) => a < b ? a : b),
      xs.reduce((a, b) => a > b ? a : b),
      ys.reduce((a, b) => a > b ? a : b),
    );
  }
}

class _EquipmentArCard extends StatelessWidget {
  final Map<String, dynamic> equipment;
  final Color color;
  final VoidCallback onDismiss;
  final VoidCallback onOpenDetails;

  const _EquipmentArCard({
    required this.equipment,
    required this.color,
    required this.onDismiss,
    required this.onOpenDetails,
  });

  @override
  Widget build(BuildContext context) {
    final status = _statusName(equipment['status']?.toString() ?? '');
    final name = equipment['nome']?.toString().trim();
    final code = equipment['codigo_patrimonial']?.toString() ?? '';
    final location = equipment['localizacao']?.toString().trim() ?? '';
    final responsible = equipment['responsavel']?.toString().trim() ?? '';
    final serial = equipment['numero_serie']?.toString().trim() ?? '';
    final description = equipment['descricao']?.toString().trim() ?? '';
    final icon = _equipmentIcon(name ?? '', description);

    return Material(
      color: Colors.transparent,
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.97),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: color, width: 2),
          boxShadow: [
            BoxShadow(
              color: color.withValues(alpha: 0.38),
              blurRadius: 24,
              spreadRadius: 2,
            ),
            const BoxShadow(
              color: Colors.black26,
              blurRadius: 16,
              offset: Offset(0, 8),
            ),
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.view_in_ar, size: 19, color: color),
                const SizedBox(width: 6),
                const Expanded(
                  child: Text(
                    'REALIDADE AUMENTADA',
                    style: TextStyle(
                      color: Color(0xFF8793A6),
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.7,
                    ),
                  ),
                ),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  tooltip: 'Ler outro QR Code',
                  onPressed: onDismiss,
                  icon: const Icon(Icons.close, size: 20),
                ),
              ],
            ),
            Text(
              code,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Color(0xFF8793A6),
                fontSize: 11,
              ),
            ),
            const SizedBox(height: 3),
            Row(
              children: [
                Icon(icon, size: 26, color: const Color(0xFF2457A7)),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    name?.isNotEmpty == true ? name! : 'Equipamento',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Color(0xFF172B4D),
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(20),
              ),
              child: Text(
                status,
                style: TextStyle(
                  color: color,
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            const SizedBox(height: 8),
            _EquipmentArInfo(label: 'Localização', value: location),
            _EquipmentArInfo(label: 'Responsável', value: responsible),
            if (serial.isNotEmpty)
              _EquipmentArInfo(label: 'Série', value: serial),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              height: 38,
              child: FilledButton.icon(
                onPressed: onOpenDetails,
                icon: const Icon(Icons.open_in_new, size: 16),
                label: const Text(
                  'Ver detalhes',
                  style: TextStyle(fontSize: 12),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _EquipmentArInfo extends StatelessWidget {
  final String label;
  final String value;

  const _EquipmentArInfo({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 3),
      child: Row(
        children: [
          SizedBox(
            width: 84,
            child: Text(
              label,
              style: const TextStyle(
                color: Color(0xFF8793A6),
                fontSize: 10,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value.isEmpty ? '—' : value,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Color(0xFF34445D),
                fontSize: 11,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ArBox {
  final double x;
  final double y;
  final double z;
  final double depth;
  final double width;
  final double height;
  final Color color;

  const _ArBox(
      this.x, this.y, this.z, this.width, this.height, this.depth, this.color);
}

class _ModelFace {
  final List<Offset> points;
  final double depth;
  final Color color;

  const _ModelFace(this.points, this.depth, this.color);
}

class _EquipmentModelPainter extends CustomPainter {
  final String equipmentName;
  final String description;
  final Color statusColor;
  final double animation;

  const _EquipmentModelPainter({
    required this.equipmentName,
    required this.description,
    required this.statusColor,
    required this.animation,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final type = _equipmentType(equipmentName, description);
    final parts = _equipmentModelParts(type, statusColor);
    final unit = math.min(size.width / 3.2, size.height / 2.8);
    final yaw = math.sin(animation * math.pi * 2) * 0.32;
    final pitch = -0.14;
    final centerX = size.width / 2;
    final groundY = size.height * 0.84 + math.sin(animation * math.pi * 2) * 2;
    const cameraDistance = 7.0;
    final cosYaw = math.cos(yaw);
    final sinYaw = math.sin(yaw);
    final cosPitch = math.cos(pitch);
    final sinPitch = math.sin(pitch);

    Offset project(double x, double y, double z) {
      final rotatedX = x * cosYaw + z * sinYaw;
      final rotatedZ = -x * sinYaw + z * cosYaw;
      final rotatedY = y * cosPitch - rotatedZ * sinPitch;
      final depth = y * sinPitch + rotatedZ * cosPitch;
      final perspective = cameraDistance / (cameraDistance - depth);
      return Offset(
        centerX + rotatedX * unit * perspective,
        groundY - rotatedY * unit * perspective,
      );
    }

    canvas.drawOval(
      Rect.fromCenter(
        center: Offset(centerX, groundY + 2),
        width: size.width * 0.58,
        height: size.height * 0.12,
      ),
      Paint()
        ..color = statusColor.withValues(alpha: 0.20)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 9),
    );

    final faces = <_ModelFace>[];
    for (final part in parts) {
      final x = part.x;
      final y = part.y;
      final z = part.z;
      final halfWidth = part.width / 2;
      final halfHeight = part.height / 2;
      final halfDepth = part.depth == 0 ? 0.015 : part.depth / 2;

      final vertices = [
        project(x - halfWidth, y - halfHeight, z - halfDepth),
        project(x + halfWidth, y - halfHeight, z - halfDepth),
        project(x + halfWidth, y + halfHeight, z - halfDepth),
        project(x - halfWidth, y + halfHeight, z - halfDepth),
        project(x - halfWidth, y - halfHeight, z + halfDepth),
        project(x + halfWidth, y - halfHeight, z + halfDepth),
        project(x + halfWidth, y + halfHeight, z + halfDepth),
        project(x - halfWidth, y + halfHeight, z + halfDepth),
      ];
      final transformedDepth = -x * sinYaw + z * cosYaw;
      const faceIndexes = <List<int>>[
        [0, 1, 2, 3],
        [4, 5, 6, 7],
        [3, 2, 6, 7],
        [4, 5, 1, 0],
        [1, 5, 6, 2],
        [4, 0, 3, 7],
      ];
      const shades = [0.62, 1.0, 1.18, 0.48, 0.78, 0.68];

      for (var index = 0; index < faceIndexes.length; index++) {
        final points =
            faceIndexes[index].map((vertex) => vertices[vertex]).toList();
        faces.add(
          _ModelFace(
            points,
            transformedDepth + (index == 1 ? halfDepth : -halfDepth),
            _shade(part.color, shades[index]),
          ),
        );
      }
    }

    faces.sort((first, second) => first.depth.compareTo(second.depth));
    for (final face in faces) {
      final path = Path()..moveTo(face.points.first.dx, face.points.first.dy);
      for (final point in face.points.skip(1)) {
        path.lineTo(point.dx, point.dy);
      }
      path.close();
      canvas.drawPath(
        path,
        Paint()
          ..color = face.color
          ..style = PaintingStyle.fill,
      );
      canvas.drawPath(
        path,
        Paint()
          ..color = Colors.white.withValues(alpha: 0.12)
          ..strokeWidth = 0.7
          ..style = PaintingStyle.stroke,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _EquipmentModelPainter oldDelegate) =>
      oldDelegate.equipmentName != equipmentName ||
      oldDelegate.description != description ||
      oldDelegate.statusColor != statusColor ||
      oldDelegate.animation != animation;
}

Color _shade(Color color, double factor) => color.withValues(
      red: (color.r * factor).clamp(0.0, 1.0),
      green: (color.g * factor).clamp(0.0, 1.0),
      blue: (color.b * factor).clamp(0.0, 1.0),
    );

String _equipmentType(String name, String description) {
  final text = '$name $description'
      .toLowerCase()
      .replaceAll(RegExp('[áàâãä]'), 'a')
      .replaceAll(RegExp('[éèêë]'), 'e')
      .replaceAll(RegExp('[íìîï]'), 'i')
      .replaceAll(RegExp('[óòôõö]'), 'o')
      .replaceAll(RegExp('[úùûü]'), 'u')
      .replaceAll('ç', 'c');

  if (RegExp(r'\b(notebook|laptop|macbook|ultrabook|chromebook)\b')
      .hasMatch(text)) {
    return 'notebook';
  }
  if (RegExp(r'\b(monitor|tela|display|lcd|televisao|tv|all[- ]?in[- ]?one)\b')
      .hasMatch(text)) {
    return 'monitor';
  }
  if (RegExp(r'\b(servidor|server|rack|nas|storage)\b').hasMatch(text)) {
    return 'servidor';
  }
  if (RegExp(r'\b(switch|comutador|hub)\b').hasMatch(text)) return 'switch';
  if (RegExp(r'\b(roteador|router|modem|gateway|firewall)\b').hasMatch(text)) {
    return 'roteador';
  }
  if (RegExp(r'\b(access ?point|ap|wi-?fi|unifi|antena)\b').hasMatch(text)) {
    return 'access_point';
  }
  if (RegExp(r'\b(impressora|printer|multifuncional|scanner|plotter)\b')
      .hasMatch(text)) {
    return 'impressora';
  }
  if (RegExp(r'\b(projetor|projector|data ?show)\b').hasMatch(text)) {
    return 'projetor';
  }
  if (RegExp(r'\b(no-?break|ups|estabilizador)\b').hasMatch(text)) {
    return 'nobreak';
  }
  if (RegExp(r'\b(computador|desktop|cpu|gabinete|pc|workstation|micro)\b')
      .hasMatch(text)) {
    return 'computador';
  }
  return 'generico';
}

List<_ArBox> _equipmentModelParts(String type, Color statusColor) {
  const body = Color(0xFF2B2F36);
  const lightBody = Color(0xFFD9DDE3);
  const detail = Color(0xFF14171C);
  const metal = Color(0xFF9AA3AD);
  const screen = Color(0xFF28568A);
  const port = Color(0xFF090B0E);
  const led = Color(0xFF3DDC84);
  final parts = <_ArBox>[];

  void box(
    double x,
    double y,
    double z,
    double width,
    double height,
    double depth,
    Color color,
  ) {
    parts.add(_ArBox(x, y, z, width, height, depth, color));
  }

  switch (type) {
    case 'monitor':
      box(0, 0.03, 0.3, 0.95, 0.05, 0.6, metal);
      box(0, 0.36, 0.22, 0.14, 0.62, 0.08, metal);
      box(0, 1.4, 0.32, 2.4, 1.55, 0.1, body);
      box(0, 1.42, 0.39, 2.2, 1.38, 0.015, screen);
      box(0, 0.67, 0.4, 0.45, 0.035, 0.02, statusColor);
      break;
    case 'notebook':
      box(0, 0.04, 0.7, 2.2, 0.08, 1.4, metal);
      box(0, 0.09, 0.58, 1.9, 0.02, 0.7, detail);
      box(0, 0.1, 1.12, 0.65, 0.02, 0.32, lightBody);
      box(0, 0.78, 0.04, 2.15, 1.35, 0.06, metal);
      box(0, 0.78, 0.08, 1.98, 1.2, 0.015, screen);
      break;
    case 'computador':
      box(0, 0.9, 0.8, 0.85, 1.75, 1.6, body);
      box(0, 0.03, 0.8, 0.86, 0.06, 1.5, detail);
      box(0, 1.55, 1.62, 0.7, 0.18, 0.02, detail);
      for (var row = 0; row < 6; row++) {
        box(0, 0.45 + row * 0.1, 1.62, 0.55, 0.03, 0.02, port);
      }
      box(-0.15, 1.25, 1.62, 0.1, 0.06, 0.02, port);
      box(0.0, 1.25, 1.62, 0.1, 0.06, 0.02, port);
      box(0.22, 1.25, 1.64, 0.07, 0.07, 0.025, statusColor);
      box(0.22, 1.12, 1.64, 0.04, 0.04, 0.025, led);
      break;
    case 'switch':
      box(0, 0.15, 0.55, 2.7, 0.3, 1.1, const Color(0xFF3A4049));
      box(-1.39, 0.15, 1.05, 0.12, 0.3, 0.06, metal);
      box(1.39, 0.15, 1.05, 0.12, 0.3, 0.06, metal);
      for (var row = 0; row < 2; row++) {
        for (var index = 0; index < 8; index++) {
          final x = -1.05 + index * 0.28;
          final y = 0.08 + row * 0.12;
          box(x, y, 1.1, 0.12, 0.085, 0.04, port);
          box(x + 0.04, y + 0.05, 1.13, 0.025, 0.025, 0.02, led);
        }
      }
      break;
    case 'roteador':
      box(0, 0.2, 0.6, 1.8, 0.3, 1.2, body);
      for (final x in [-0.65, 0.0, 0.65]) {
        box(x, 0.9, 0.1, 0.05, 1.2, 0.05, detail);
      }
      for (var index = 0; index < 5; index++) {
        box(-0.4 + index * 0.2, 0.27, 1.21, 0.05, 0.04, 0.02,
            index == 0 ? statusColor : led);
      }
      break;
    case 'access_point':
      box(0, 0.9, 0.09, 1.7, 1.7, 0.18, lightBody);
      box(0, 0.9, 0.19, 0.7, 0.7, 0.03, statusColor);
      break;
    case 'servidor':
      box(0, 1.2, 0.6, 1.5, 2.4, 1.2, const Color(0xFF1D2026));
      for (var row = 0; row < 5; row++) {
        final y = 0.35 + row * 0.42;
        box(0, y, 1.22, 1.3, 0.34, 0.05, const Color(0xFF3A4049));
        for (var disk = 0; disk < 4; disk++) {
          box(-0.35 + disk * 0.24, y + 0.06, 1.26, 0.2, 0.08, 0.02, port);
        }
        box(0.52, y, 1.26, 0.04, 0.04, 0.02, statusColor);
      }
      break;
    case 'impressora':
      box(0, 0.55, 0.65, 1.8, 0.85, 1.4, lightBody);
      box(0, 1.02, 0.45, 1.5, 0.12, 0.8, metal);
      box(0, 0.45, 1.36, 1.35, 0.36, 0.08, body);
      box(0, 0.95, 1.37, 0.72, 0.28, 0.03, detail);
      box(0, 1.18, 0.9, 0.95, 0.08, 0.55, const Color(0xFFF7F7F2));
      box(0.62, 0.9, 1.38, 0.05, 0.05, 0.03, statusColor);
      break;
    case 'projetor':
      box(0, 0.35, 0.7, 1.8, 0.55, 1.4, lightBody);
      box(-0.45, 0.35, 1.47, 0.35, 0.35, 0.12, detail);
      box(-0.45, 0.35, 1.54, 0.22, 0.22, 0.03, const Color(0xFF9FD0FF));
      box(0.4, 0.55, 1.4, 0.04, 0.3, 0.02, port);
      box(0.5, 0.55, 1.4, 0.04, 0.3, 0.02, port);
      break;
    case 'nobreak':
      box(0, 0.7, 0.8, 0.85, 1.4, 1.6, body);
      box(0, 1.1, 1.61, 0.5, 0.22, 0.02, screen);
      box(-0.12, 0.8, 1.62, 0.12, 0.12, 0.03, detail);
      box(0.12, 0.8, 1.62, 0.12, 0.12, 0.03, detail);
      box(0.28, 0.8, 1.64, 0.05, 0.05, 0.02, statusColor);
      break;
    default:
      box(0, 0.5, 0.5, 1.3, 1.0, 1.0, body);
      box(0, 0.55, 1.01, 0.9, 0.5, 0.02, detail);
      box(0.45, 0.2, 1.03, 0.07, 0.07, 0.02, statusColor);
  }

  return parts;
}

class _TrackedQrPainter extends CustomPainter {
  final List<Offset> corners;
  final Color color;

  const _TrackedQrPainter({required this.corners, required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    if (corners.length != 4) return;

    final qrPath = Path()
      ..moveTo(corners[0].dx, corners[0].dy)
      ..lineTo(corners[1].dx, corners[1].dy)
      ..lineTo(corners[2].dx, corners[2].dy)
      ..lineTo(corners[3].dx, corners[3].dy)
      ..close();

    canvas.drawPath(
      qrPath,
      Paint()
        ..color = color.withValues(alpha: 0.16)
        ..style = PaintingStyle.fill,
    );
    canvas.drawPath(
      qrPath,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3,
    );
    canvas.drawPath(
      qrPath,
      Paint()
        ..color = color.withValues(alpha: 0.45)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 12
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 10),
    );

    final cornerPath = Path();
    for (var index = 0; index < corners.length; index++) {
      final current = corners[index];
      final previous = corners[(index + corners.length - 1) % corners.length];
      final next = corners[(index + 1) % corners.length];
      final toPrevious = (previous - current) * 0.25;
      final toNext = (next - current) * 0.25;
      cornerPath
        ..moveTo(current.dx + toPrevious.dx, current.dy + toPrevious.dy)
        ..lineTo(current.dx, current.dy)
        ..lineTo(current.dx + toNext.dx, current.dy + toNext.dy);
    }

    canvas.drawPath(
      cornerPath,
      Paint()
        ..color = Colors.white
        ..strokeWidth = 8
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..style = PaintingStyle.stroke,
    );
    canvas.drawPath(
      cornerPath,
      Paint()
        ..color = color
        ..strokeWidth = 4
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..style = PaintingStyle.stroke,
    );
  }

  @override
  bool shouldRepaint(covariant _TrackedQrPainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.corners != corners;
}

Color _statusColor(String status) {
  switch (status.toUpperCase()) {
    case 'DISPONIVEL':
      return const Color(0xFF16A36A);
    case 'EM_USO':
      return const Color(0xFF3977DC);
    case 'EM_MANUTENCAO':
      return const Color(0xFFE69A32);
    case 'INATIVO':
    default:
      return const Color(0xFF8994A6);
  }
}

String _statusName(String status) {
  switch (status.toUpperCase()) {
    case 'DISPONIVEL':
      return 'Disponível';
    case 'EM_USO':
      return 'Em uso';
    case 'EM_MANUTENCAO':
      return 'Em manutenção';
    case 'INATIVO':
      return 'Inativo';
    default:
      return status.isEmpty ? 'Não informado' : status;
  }
}

IconData _equipmentIcon(String name, String description) {
  final text = '$name $description'.toLowerCase();
  if (text.contains('notebook') || text.contains('laptop')) {
    return Icons.laptop_mac;
  }
  if (text.contains('monitor') || text.contains('tela')) {
    return Icons.monitor;
  }
  if (text.contains('impressora') || text.contains('printer')) {
    return Icons.print;
  }
  if (text.contains('servidor') || text.contains('server')) {
    return Icons.dns;
  }
  if (text.contains('roteador') || text.contains('router')) {
    return Icons.router;
  }
  if (text.contains('switch')) {
    return Icons.hub;
  }
  return Icons.devices_other;
}
