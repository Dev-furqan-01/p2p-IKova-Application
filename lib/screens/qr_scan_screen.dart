import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../core/webrtc/directory_service.dart';
import '../theme/app_colors.dart';
import '../theme/app_text.dart';

/// Camera QR scanner for peer identity — scans an `ikova://add?...` invite
/// or a bare `@handle` and pops the raw value for the caller to verify.
class QrScanScreen extends StatefulWidget {
  const QrScanScreen({super.key});

  @override
  State<QrScanScreen> createState() => _QrScanScreenState();
}

class _QrScanScreenState extends State<QrScanScreen> {
  final _controller = MobileScannerController(
    detectionSpeed: DetectionSpeed.noDuplicates,
  );
  bool _handled = false;
  String? _torchOn;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _onDetect(BarcodeCapture capture) {
    if (_handled) return;
    for (final barcode in capture.barcodes) {
      final value = barcode.rawValue;
      if (value == null) continue;
      // Accept only peer-invite-ish payloads — anything else is ignored so
      // random QR codes don't hijack the flow.
      if (DirectoryService.handleFromInput(value) == null) continue;
      _handled = true;
      Navigator.of(context).pop(value);
      return;
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: Text('Scan Identity QR', style: AppText.headline(context)),
        actions: [
          IconButton(
            icon: Icon(_torchOn == 'on' ? Icons.flash_on : Icons.flash_off),
            onPressed: () async {
              await _controller.toggleTorch();
              if (mounted) {
                setState(() => _torchOn = _torchOn == 'on' ? 'off' : 'on');
              }
            },
          ),
        ],
      ),
      body: Stack(
        children: [
          MobileScanner(controller: _controller, onDetect: _onDetect),
          Center(
            child: Container(
              width: 240,
              height: 240,
              decoration: BoxDecoration(
                border: Border.all(color: p.accent, width: 3),
                borderRadius: BorderRadius.circular(20),
              ),
            ),
          ),
          Positioned(
            left: 24,
            right: 24,
            bottom: 48,
            child: Text(
              'Point at an iKova peer QR or invite link',
              textAlign: TextAlign.center,
              style: AppText.bodySecondary(context)
                  .copyWith(color: Colors.white70),
            ),
          ),
        ],
      ),
    );
  }
}
