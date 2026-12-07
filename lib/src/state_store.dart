import 'dart:convert';
import 'dart:io';

import 'protocol.dart';

/// Guarda o último estado aplicado em ~/.config/s20g_rgb/state.json.
/// O chip do S20G não devolve o estado de forma confiável, então esta é a fonte da verdade do app.
class StateStore {
  static File get _file {
    // Variável vazia ou relativa é inválida pela especificação XDG: usa o padrão.
    final xdg = Platform.environment['XDG_CONFIG_HOME'] ?? '';
    final base = xdg.startsWith('/') ? xdg : '${Platform.environment['HOME']}/.config';
    return File('$base/s20g_rgb/state.json');
  }

  static RgbState? load() {
    try {
      final f = _file;
      if (!f.existsSync()) return null;
      return RgbState.fromJson(jsonDecode(f.readAsStringSync()) as Map<String, Object?>);
    } catch (_) {
      return null;
    }
  }

  static void save(RgbState s) {
    try {
      final f = _file;
      f.parent.createSync(recursive: true);
      f.writeAsStringSync(jsonEncode(s.toJson()));
    } catch (_) {
      // não é crítico
    }
  }
}
