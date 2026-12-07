// Helper que roda como root (via pkexec) e fala com o SSD.
//
// Modos:
//   s20g_helper                  -> servidor JSON por linhas em stdin/stdout (usado pelo app)
//   s20g_helper --apply ARQ.json -> aplica um estado salvo e sai (usado pelo serviço de boot)
// Opções: --device /dev/nvmeX (padrão /dev/nvme0), --fake (simula o chip, para testes)

import 'dart:convert';
import 'dart:io';

import 'package:s20g_rgb/src/protocol.dart';

const _installDir = '/usr/local/lib/s20g-rgb';
const _stateFile = '/etc/s20g-rgb.json';
const _unitFile = '/etc/systemd/system/s20g-rgb.service';

Future<void> main(List<String> args) async {
  final fake = args.contains('--fake') || Platform.environment['S20G_FAKE'] == '1';
  final devIdx = args.indexOf('--device');
  final device = devIdx >= 0 && devIdx + 1 < args.length ? args[devIdx + 1] : '/dev/nvme0';

  EneBus openBus() => fake ? FakeEneBus() : NvmeEneBus.open(device);

  // Não há modo de diagnóstico de leitura: no S20G, leituras longas (24 bytes) do chip
  // deixaram o chip de LED sem responder até desligar o PC.

  final applyIdx = args.indexOf('--apply');
  if (applyIdx >= 0) {
    final state = RgbState.fromJson(jsonDecode(File(args[applyIdx + 1]).readAsStringSync()) as Map<String, Object?>);
    final bus = openBus();
    try {
      // No boot não exige o 68 02: a leitura do chip não é confiável no S20G.
      S20gController(bus).apply(state);
    } finally {
      bus.close();
    }
    return;
  }

  EneBus? bus;
  S20gController ctl() => S20gController(bus ??= openBus());

  await for (final line in stdin.transform(utf8.decoder).transform(const LineSplitter())) {
    if (line.trim().isEmpty) continue;
    Map<String, Object?> reply;
    try {
      final req = jsonDecode(line) as Map<String, Object?>;
      reply = {'ok': true, ...await _handle(req, ctl, device, fake)};
    } catch (e) {
      reply = {'ok': false, 'error': e.toString()};
    }
    stdout.writeln(jsonEncode(reply));
    await stdout.flush();
  }
  bus?.close();
}

Future<Map<String, Object?>> _handle(
    Map<String, Object?> req, S20gController Function() ctl, String device, bool fake) async {
  switch (req['cmd']) {
    case 'detect':
      // Identificação principal pelo sistema (confiável); a resposta 68 02 do chip
      // é só informativa, porque a leitura no S20G às vezes volta ff ff / 68 00.
      final sys = '/sys/class/nvme/${device.split('/').last}';
      String rd(String p) {
        try {
          return File(p).readAsStringSync().trim();
        } catch (_) {
          return '';
        }
      }

      final model = fake ? 'XPG SPECTRIX S20G (simulado)' : rd('$sys/model');
      final pci = fake ? '0x10ec:0x5765' : '${rd('$sys/device/vendor')}:${rd('$sys/device/device')}';
      final supported = model.toUpperCase().contains('SPECTRIX S20G') && pci == '0x10ec:0x5765';
      bool chip;
      try {
        chip = ctl().detect();
      } catch (_) {
        chip = false;
      }
      return {'found': supported, 'chip': chip, 'model': model, 'pci': pci, 'device': device};
    case 'apply':
      ctl().apply(RgbState.fromJson(req['state'] as Map<String, Object?>));
      return {};
    case 'boot_status':
      return {'installed': !fake && File(_unitFile).existsSync()};
    case 'boot_install':
      if (fake) return {};
      final state = RgbState.fromJson(req['state'] as Map<String, Object?>);
      await _bootInstall(state, device);
      return {};
    case 'boot_remove':
      if (fake) return {};
      await _bootRemove();
      return {};
    default:
      throw ArgumentError('comando desconhecido: ${req['cmd']}');
  }
}

Future<void> _run(String exe, List<String> args) async {
  final r = await Process.run(exe, args);
  if (r.exitCode != 0) throw ProcessException(exe, args, '${r.stderr}'.trim(), r.exitCode);
}

Future<void> _bootInstall(RgbState state, String device) async {
  Directory(_installDir).createSync(recursive: true);
  final target = '$_installDir/s20g_helper';
  final self = Platform.resolvedExecutable;
  if (self != target) File(self).copySync(target);
  await _run('chmod', ['755', target]);
  File(_stateFile).writeAsStringSync(jsonEncode(state.toJson()));
  File(_unitFile).writeAsStringSync('''
[Unit]
Description=XPG Spectrix S20G - aplicar cor RGB
After=local-fs.target

[Service]
Type=oneshot
ExecStart=$target --device $device --apply $_stateFile

[Install]
WantedBy=multi-user.target
''');
  await _run('systemctl', ['daemon-reload']);
  await _run('systemctl', ['enable', 's20g-rgb.service']);
}

Future<void> _bootRemove() async {
  if (File(_unitFile).existsSync()) {
    await _run('systemctl', ['disable', 's20g-rgb.service']);
    File(_unitFile).deleteSync();
    await _run('systemctl', ['daemon-reload']);
  }
  for (final p in [_stateFile]) {
    if (File(p).existsSync()) File(p).deleteSync();
  }
  final dir = Directory(_installDir);
  if (dir.existsSync()) dir.deleteSync(recursive: true);
}
