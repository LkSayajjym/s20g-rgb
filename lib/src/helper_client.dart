import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'protocol.dart';

/// Inicia o helper como root (pkexec, uma senha por sessão) e troca JSON por linhas.
class HelperClient {
  HelperClient._(this._proc) {
    _proc.stdout.transform(const Utf8Decoder(allowMalformed: true)).transform(const LineSplitter()).listen(_onLine, onDone: _onDone);
    // Se o helper morrer, escrever no stdin dá broken pipe; o erro já aparece em call().
    _proc.stdin.done.catchError((_) {});
    _proc.stderr.transform(const Utf8Decoder(allowMalformed: true)).listen((s) {
      _stderr.write(s);
      if (_stderr.length > 4000) {
        final keep = _stderr.toString().substring(_stderr.length - 2000);
        _stderr
          ..clear()
          ..write(keep);
      }
    }, onError: (_) {});
  }

  final Process _proc;
  final _pending = Queue<Completer<Map<String, Object?>>>();
  final _stderr = StringBuffer();
  bool _closed = false;
  Future<void> _chain = Future.value();

  static bool get fake => Platform.environment['S20G_FAKE'] == '1';

  /// Helper ao lado do executável do app (bundle). O caminho em build/helper, relativo à
  /// pasta atual, só é aceito com S20G_DEV=1: senão qualquer pasta gravável pelo usuário
  /// poderia fornecer um binário que seria executado como root.
  static String helperPath() {
    final exeDir = File(Platform.resolvedExecutable).parent.path;
    final candidates = [
      '$exeDir/s20g_helper',
      if (Platform.environment['S20G_DEV'] == '1') '${Directory.current.path}/build/helper/s20g_helper',
    ];
    for (final p in candidates) {
      if (File(p).existsSync()) return File(p).absolute.path;
    }
    throw StateError('s20g_helper não encontrado. Rode ./build.sh primeiro.');
  }

  static Future<HelperClient> start() async {
    final helper = helperPath();
    final proc = fake ? await Process.start(helper, ['--fake']) : await Process.start('pkexec', [helper]);
    return HelperClient._(proc);
  }

  void _onLine(String line) {
    if (_pending.isEmpty) return;
    final c = _pending.removeFirst();
    try {
      c.complete(jsonDecode(line) as Map<String, Object?>);
    } catch (_) {
      c.completeError(HelperException('Resposta inválida do helper: $line'));
    }
  }

  void _onDone() {
    _closed = true;
    final err = _stderr.toString().trim();
    while (_pending.isNotEmpty) {
      _pending.removeFirst().completeError(HelperException(
          err.isEmpty ? 'O processo com permissão de root foi encerrado (senha cancelada?)' : err));
    }
  }

  /// Envia um pedido; pedidos são serializados para manter a ordem das escritas no chip.
  Future<Map<String, Object?>> call(String cmd, [Map<String, Object?> extra = const {}]) {
    final result = _chain.then((_) async {
      if (_closed) throw HelperException('Sem conexão com o SSD');
      final c = Completer<Map<String, Object?>>();
      _pending.add(c);
      _proc.stdin.writeln(jsonEncode({'cmd': cmd, ...extra}));
      await _proc.stdin.flush();
      final reply = await c.future;
      if (reply['ok'] != true) throw HelperException('${reply['error']}');
      return reply;
    });
    _chain = result.then((_) {}, onError: (_) {});
    return result;
  }

  Future<({bool found, bool chip, String model, String pci})> detect() async {
    final r = await call('detect');
    return (found: r['found'] == true, chip: r['chip'] == true, model: '${r['model']}', pci: '${r['pci']}');
  }

  Future<void> apply(RgbState s) => call('apply', {'state': s.toJson()});
  Future<bool> bootStatus() async => (await call('boot_status'))['installed'] == true;
  Future<void> bootInstall(RgbState s) => call('boot_install', {'state': s.toJson()});
  Future<void> bootRemove() => call('boot_remove');

  bool get isAlive => !_closed;

  void dispose() {
    if (_closed) return;
    _proc.stdin.close();
  }
}

class HelperException implements Exception {
  HelperException(this.message);
  final String message;
  @override
  String toString() => message;
}
