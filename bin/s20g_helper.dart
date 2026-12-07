// Helper que roda como root (via pkexec) e fala com o SSD.
//
// Modos:
//   s20g_helper          -> servidor JSON por linhas em stdin/stdout (usado pelo app)
//   s20g_helper --boot   -> aplica /etc/s20g-rgb.json e sai (usado pelo serviço de boot)
//   --fake               -> simula o chip, para testes
//
// Segurança: o helper não aceita caminhos nem dispositivos vindos de fora. Ele mesmo
// localiza o S20G no sysfs (modelo + controlador 10ec:5765) e só lê o arquivo de estado fixo.

import 'dart:convert';
import 'dart:io';

import 'package:s20g_rgb/src/protocol.dart';

const _stateFile = '/etc/s20g-rgb.json';
const _unitFile = '/etc/systemd/system/s20g-rgb.service';
const _installedHelper = '/opt/s20g-rgb/s20g_helper'; // instalado pelo .deb / install.sh
const _localDir = '/var/lib/s20g-rgb'; // cópia usada quando o app não está instalado
const _legacyDir = '/usr/local/lib/s20g-rgb'; // usado pela v1.0.0

Future<void> main(List<String> args) async {
  final fake = args.contains('--fake') || Platform.environment['S20G_FAKE'] == '1';

  // Argumentos aceitos: --fake, --boot e, por compatibilidade com units da v1.0.0,
  // `--apply /etc/s20g-rgb.json` (só esse caminho). Qualquer outra coisa é recusada.
  var boot = false;
  for (var i = 0; i < args.length; i++) {
    switch (args[i]) {
      case '--fake':
        break;
      case '--boot':
        boot = true;
      case '--apply' when i + 1 < args.length && args[i + 1] == _stateFile:
        boot = true;
        i++;
      default:
        stderr.writeln('Argumento não aceito: ${_short(args[i])}\n'
            'Uso: s20g_helper [--fake] [--boot]   (--apply aceita só $_stateFile)');
        exit(2);
    }
  }
  if (boot) exit(await _boot(fake));

  NvmeDisk? disk;
  EneBus? bus;
  S20gController ctl() {
    if (bus == null) {
      if (fake) {
        bus = FakeEneBus();
      } else {
        disk ??= findS20g();
        final d = disk;
        if (d == null) throw StateError('XPG Spectrix S20G não encontrado');
        bus = NvmeEneBus.open(d.device);
      }
    }
    return S20gController(bus!);
  }

  await for (final line in stdin.transform(const Utf8Decoder(allowMalformed: true)).transform(const LineSplitter())) {
    if (line.trim().isEmpty) continue;
    Map<String, Object?> reply;
    try {
      final req = jsonDecode(line) as Map<String, Object?>;
      reply = {'ok': true, ...await _handle(req, ctl, fake)};
    } catch (e) {
      reply = {'ok': false, 'error': _short(e.toString(), 300)};
    }
    stdout.writeln(jsonEncode(reply));
    await stdout.flush();
  }
  bus?.close();
}

/// Serviço de boot: espera o S20G aparecer (até 15 s) e aplica o estado salvo.
Future<int> _boot(bool fake) async {
  // No modo simulado, S20G_STATE permite testar o boot sem tocar no /etc real.
  final stateFile = fake ? (Platform.environment['S20G_STATE'] ?? _stateFile) : _stateFile;
  final RgbState state;
  try {
    state = RgbState.fromJson(jsonDecode(File(stateFile).readAsStringSync()) as Map<String, Object?>);
  } catch (e) {
    stderr.writeln('Estado inválido em $stateFile: $e');
    return 1;
  }
  EneBus? bus;
  if (fake) {
    bus = FakeEneBus();
  } else {
    // O sysfs pode listar o SSD antes de o udev criar /dev/nvmeN: tenta de novo nos dois casos.
    Object? lastError;
    for (var i = 0; i < 30 && bus == null; i++) {
      try {
        final d = findS20g();
        if (d != null) {
          bus = NvmeEneBus.open(d.device);
          break;
        }
      } catch (e) {
        lastError = e;
      }
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    if (bus == null && lastError != null) stderr.writeln('Último erro: $lastError');
  }
  if (bus == null) {
    stderr.writeln('XPG Spectrix S20G não encontrado; nada foi enviado.');
    return 1;
  }
  try {
    // Não exige o 68 02: a leitura do chip não é confiável no S20G.
    S20gController(bus).apply(state);
  } on NvmeException catch (e) {
    stderr.writeln('Falha ao enviar a cor: $e');
    return 1;
  } finally {
    bus.close();
  }
  return 0;
}

Future<Map<String, Object?>> _handle(Map<String, Object?> req, S20gController Function() ctl, bool fake) async {
  switch (req['cmd']) {
    case 'detect':
      // Identificação principal pelo sysfs (confiável); a resposta 68 02 do chip
      // é só informativa, porque a leitura no S20G às vezes volta ff ff / 68 00.
      final disk = fake
          ? (device: '/dev/nvme0', model: 'XPG SPECTRIX S20G (simulado)', pci: s20gPci)
          : findS20g();
      if (disk == null) return {'found': false, 'chip': false, 'model': _otherModels(), 'pci': '', 'device': ''};
      bool chip;
      try {
        chip = ctl().detect();
      } catch (_) {
        chip = false;
      }
      return {'found': true, 'chip': chip, 'model': disk.model, 'pci': disk.pci, 'device': disk.device};
    case 'apply':
      ctl().apply(RgbState.fromJson(req['state'] as Map<String, Object?>));
      return {};
    case 'boot_status':
      return {'installed': !fake && File(_unitFile).existsSync()};
    case 'boot_install':
      final state = RgbState.fromJson(req['state'] as Map<String, Object?>);
      if (fake) return {};
      await _bootInstall(state);
      return {};
    case 'boot_remove':
      if (fake) return {};
      await _bootRemove();
      return {};
    default:
      throw ArgumentError('comando desconhecido: ${_short('${req['cmd']}')}');
  }
}

/// Corta textos vindos de fora antes de ecoá-los em mensagens.
String _short(String s, [int max = 64]) => s.length <= max ? s : '${s.substring(0, max)}…';

/// Modelos NVMe presentes, para a mensagem de "SSD não suportado".
String _otherModels() {
  try {
    final dir = Directory('/sys/class/nvme');
    final models = [
      for (final e in dir.listSync())
        if (File('${e.path}/model').existsSync()) File('${e.path}/model').readAsStringSync().trim(),
    ];
    return models.isEmpty ? 'nenhum SSD NVMe' : models.join(', ');
  } catch (_) {
    return 'desconhecido';
  }
}

Future<void> _run(String exe, List<String> args) async {
  final r = await Process.run(exe, args);
  if (r.exitCode != 0) throw ProcessException(exe, args, '${r.stderr}'.trim(), r.exitCode);
}

/// Caminho do helper que o serviço vai executar. Quando o app está instalado em /opt (do root),
/// usa esse binário direto — assim um upgrade do pacote também atualiza o serviço.
Future<String> _bootHelperPath() async {
  if (File(_installedHelper).existsSync()) return _installedHelper;
  final dir = Directory(_localDir)..createSync(recursive: true);
  await _run('chmod', ['755', dir.path]);
  final target = '${dir.path}/s20g_helper';
  // Copia de /proc/self/exe (o binário que já está rodando e foi autorizado), não pelo caminho:
  // se o helper veio de uma pasta do usuário, o arquivo lá pode ter sido trocado depois do pkexec.
  _writeAtomic(target, File('/proc/self/exe').readAsBytesSync(), mode: '755');
  return target;
}

/// Grava num temporário na mesma pasta, faz fsync e renomeia: uma queda de energia
/// deixa o arquivo antigo ou o novo, nunca um pela metade.
void _writeAtomic(String path, List<int> bytes, {String mode = '644'}) {
  final tmp = File('$path.tmp');
  if (tmp.existsSync()) tmp.deleteSync();
  final raf = tmp.openSync(mode: FileMode.writeOnly);
  try {
    raf.writeFromSync(bytes);
    raf.flushSync();
  } finally {
    raf.closeSync();
  }
  final r = Process.runSync('chmod', [mode, tmp.path]);
  if (r.exitCode != 0) throw ProcessException('chmod', [mode, tmp.path], '${r.stderr}', r.exitCode);
  tmp.renameSync(path);
  // fsync da pasta para que o rename também sobreviva a uma queda de energia.
  Process.runSync('sync', [File(path).parent.path]);
}

Future<void> _bootInstall(RgbState state) async {
  final helper = await _bootHelperPath();
  _writeAtomic(_stateFile, utf8.encode(jsonEncode(state.toJson())));
  // Só constantes entram na unit: nenhum valor vindo do app é interpolado aqui.
  _writeAtomic(_unitFile, utf8.encode('''
[Unit]
Description=XPG Spectrix S20G - aplicar cor RGB
After=local-fs.target systemd-udevd.service

[Service]
Type=oneshot
ExecStart=$helper --boot
TimeoutStartSec=30

[Install]
WantedBy=multi-user.target
'''));
  await _run('systemctl', ['daemon-reload']);
  await _run('systemctl', ['enable', 's20g-rgb.service']);
  final legacy = Directory(_legacyDir);
  if (legacy.existsSync()) legacy.deleteSync(recursive: true);
}

Future<void> _bootRemove() async {
  if (File(_unitFile).existsSync()) {
    await _run('systemctl', ['disable', 's20g-rgb.service']);
    File(_unitFile).deleteSync();
    await _run('systemctl', ['daemon-reload']);
  }
  if (File(_stateFile).existsSync()) File(_stateFile).deleteSync();
  for (final p in [_localDir, _legacyDir]) {
    final dir = Directory(p);
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  }
}
