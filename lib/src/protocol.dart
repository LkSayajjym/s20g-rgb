// Protocolo RGB do XPG Spectrix S20G (controlador Realtek RTS5765DL + chip ENE).
//
// Extraído do AacHal_x64.dll (ENE Technology), classe EHDCtrlRealTekInboxNVMe:
// comandos NVMe admin de fabricante 0xFA (ler) / 0xFB (escrever), que o firmware
// do SSD repassa ao chip de LED ENE no endereço I2C 0x67 (0xCE em 8 bits).
//
// Este arquivo não depende do Flutter: é usado pelo helper que roda como root.

import 'dart:ffi';
import 'dart:io' show Directory, File, sleep;
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

/// Registradores do chip ENE usados pelo software oficial.
abstract final class EneReg {
  static const ident = 0xF01C; // 2 bytes: 68 02
  static const colorsDirect = 0x8100; // 8 x (R, B, G)
  static const colorsEffect = 0x8160; // 8 x (R, B, G)
  static const mode = 0x8020; // [direto, efeito, velocidade, direção]
  static const apply = 0x802F; // escrever 1
}

const ledCount = 8;

class Effect {
  const Effect(this.id, this.name, {this.speed = false, this.direction = false, this.usesColors = true});
  final int id;
  final String name;
  final bool speed;
  final bool direction;
  final bool usesColors;
}

/// id 0 = modo direto (cores fixas por LED, sem animação).
/// Os demais números vêm da tabela de efeitos da DLL e batem com os modos ENE do OpenRGB.
const effects = <Effect>[
  Effect(0, 'Direto'),
  Effect(1, 'Static'),
  Effect(2, 'Breathing', speed: true),
  Effect(3, 'Strobing', speed: true),
  Effect(4, 'Color cycle', speed: true, usesColors: false),
  Effect(5, 'Rainbow', speed: true, direction: true, usesColors: false),
  Effect(6, 'Breath rainbow', speed: true, usesColors: false),
  Effect(7, 'Comet', speed: true, direction: true),
  Effect(8, 'Rainbow comet', speed: true, direction: true, usesColors: false),
  Effect(9, 'Moving flash', speed: true, direction: true),
  Effect(10, 'Flash and dash', speed: true, direction: true, usesColors: false),
  Effect(11, 'Wave', speed: true, usesColors: false),
  Effect(12, 'Glowing yoyo', speed: true, usesColors: false),
  Effect(13, 'Starry night', speed: true),
];

Effect effectById(int id) => effects.firstWhere((e) => e.id == id, orElse: () => effects.first);

class Rgb {
  const Rgb(this.r, this.g, this.b);
  final int r, g, b;
  static const off = Rgb(0, 0, 0);

  factory Rgb.fromJson(Object? j) {
    final l = (j as List).cast<num>();
    return Rgb(l[0].toInt() & 0xFF, l[1].toInt() & 0xFF, l[2].toInt() & 0xFF);
  }
  List<int> toJson() => [r, g, b];

  @override
  bool operator ==(Object other) => other is Rgb && other.r == r && other.g == g && other.b == b;
  @override
  int get hashCode => Object.hash(r, g, b);
}

class RgbState {
  RgbState({required this.effect, required List<Rgb> colors, this.speed = 1, this.direction = 0})
      : colors = List.unmodifiable(colors) {
    if (this.colors.length != ledCount) throw ArgumentError('São necessárias $ledCount cores');
  }

  final int effect; // 0..13
  final List<Rgb> colors;
  final int speed; // 0 = rápido .. 2 = lento
  final int direction; // 0 / 1

  factory RgbState.solid(Rgb c) => RgbState(effect: 0, colors: List.filled(ledCount, c));

  RgbState copyWith({int? effect, List<Rgb>? colors, int? speed, int? direction}) => RgbState(
        effect: effect ?? this.effect,
        colors: colors ?? this.colors,
        speed: speed ?? this.speed,
        direction: direction ?? this.direction,
      );

  factory RgbState.fromJson(Map<String, Object?> j) => RgbState(
        effect: (j['effect'] as num).toInt().clamp(0, 13),
        colors: (j['colors'] as List).map(Rgb.fromJson).toList(),
        speed: ((j['speed'] as num?) ?? 1).toInt().clamp(0, 2),
        direction: ((j['direction'] as num?) ?? 0).toInt() & 1,
      );

  Map<String, Object?> toJson() => {
        'effect': effect,
        'colors': [for (final c in colors) c.toJson()],
        'speed': speed,
        'direction': direction,
      };
}

/// Um SSD encontrado no sysfs.
typedef NvmeDisk = ({String device, String model, String pci});

const s20gPci = '0x10ec:0x5765'; // Realtek RTS5765DL

bool isS20g(String model, String pci) => model.toUpperCase().contains('SPECTRIX S20G') && pci == s20gPci;

/// Procura o S20G em /sys/class/nvme pelo modelo e pelo controlador.
/// O nome /dev/nvmeN não é estável entre boots, então nunca se assume /dev/nvme0.
NvmeDisk? findS20g({String sysRoot = '/sys/class/nvme'}) {
  String rd(String p) {
    try {
      return File(p).readAsStringSync().trim();
    } catch (_) {
      return '';
    }
  }

  final root = Directory(sysRoot);
  if (!root.existsSync()) return null;
  final names = root.listSync().map((e) => e.uri.pathSegments.where((s) => s.isNotEmpty).last).toList()..sort();
  for (final name in names) {
    if (!RegExp(r'^nvme[0-9]+$').hasMatch(name)) continue;
    final model = rd('$sysRoot/$name/model');
    final pci = '${rd('$sysRoot/$name/device/vendor')}:${rd('$sysRoot/$name/device/device')}';
    if (isS20g(model, pci)) return (device: '/dev/$name', model: model, pci: pci);
  }
  return null;
}

/// Acesso bruto aos registradores do chip ENE.
abstract class EneBus {
  Uint8List read(int reg, int len);
  void write(int reg, List<int> data);
  void close() {}
}

class S20gController {
  S20gController(this.bus);
  final EneBus bus;

  /// true se o chip respondeu 68 02. Como o software oficial, tenta até 5 vezes:
  /// no S20G a leitura às vezes volta ff ff ou 68 00.
  bool detect() {
    for (var i = 0; i < 5; i++) {
      try {
        final id = bus.read(EneReg.ident, 2);
        if (id[0] == 0x68 && id[1] == 0x02) return true;
      } on NvmeException {
        // tenta de novo
      }
      sleep(const Duration(milliseconds: 20));
    }
    return false;
  }

  void apply(RgbState s) {
    final direct = s.effect == 0;
    final data = <int>[for (final c in s.colors) ...[c.r, c.b, c.g]]; // chip usa R, B, G
    bus.write(direct ? EneReg.colorsDirect : EneReg.colorsEffect, data);
    bus.write(EneReg.mode, direct ? [1, 0, 0, 0] : [0, s.effect, s.speed, s.direction]);
    bus.write(EneReg.apply, [1]);
  }

  // Não há readState(): no S20G a leitura dos registradores de modo/cores não é
  // confiável (volta zeros ou lixo do controlador, ex. o número de série).
  // O software oficial também nunca lê o estado; o app guarda o último aplicado.
}

// ---------------------------------------------------------------------------
// Backend real: NVME_IOCTL_ADMIN_CMD via FFI.

typedef _OpenC = Int32 Function(Pointer<Utf8>, Int32);
typedef _OpenD = int Function(Pointer<Utf8>, int);
typedef _CloseC = Int32 Function(Int32);
typedef _CloseD = int Function(int);
typedef _IoctlC = Int32 Function(Int32, UnsignedLong, VarArgs<(Pointer<Void>,)>);
typedef _IoctlD = int Function(int, int, Pointer<Void>);
typedef _ErrnoC = Pointer<Int32> Function();
typedef _ErrnoD = Pointer<Int32> Function();

class NvmeException implements Exception {
  NvmeException(this.message);
  final String message;
  @override
  String toString() => message;
}

class NvmeEneBus extends EneBus {
  NvmeEneBus._(this._fd);

  static const _adminCmd = 0xC0484E41; // _IOWR('N', 0x41, struct nvme_passthru_cmd)
  static const _oRdonly = 0;
  static const _oCloexec = 0x80000; // não vaza o fd para processos filhos (systemctl)
  static final _libc = DynamicLibrary.open('libc.so.6');
  static final _open = _libc.lookupFunction<_OpenC, _OpenD>('open', isLeaf: true);
  static final _close = _libc.lookupFunction<_CloseC, _CloseD>('close', isLeaf: true);
  // isLeaf: o ioctl pode bloquear até o timeout de 1 s; aceitável porque só o helper o usa,
  // num isolate único e sem UI. Em troca o errno lido logo depois não é alterado pela VM.
  static final _ioctl = _libc.lookupFunction<_IoctlC, _IoctlD>('ioctl', isLeaf: true);
  static final _errno = _libc.lookupFunction<_ErrnoC, _ErrnoD>('__errno_location', isLeaf: true);

  final int _fd;

  static NvmeEneBus open(String path) {
    final p = path.toNativeUtf8();
    try {
      final fd = _open(p, _oRdonly | _oCloexec);
      if (fd < 0) throw NvmeException('Não foi possível abrir $path (errno ${_errno().value})');
      return NvmeEneBus._(fd);
    } finally {
      malloc.free(p);
    }
  }

  static int _cdw12(int reg) => ((((reg & 0xFF) << 8) | (reg >> 8)) << 16) | 0xCE;

  Uint8List _admin(int opcode, int reg, int cdw13, Uint8List buf) {
    final dwords = (buf.length + 3) ~/ 4;
    final data = calloc<Uint8>(dwords * 4);
    final cmd = calloc<Uint8>(72);
    try {
      data.asTypedList(buf.length).setAll(0, buf);
      // struct nvme_passthru_cmd (linux/nvme_ioctl.h), 72 bytes
      final t = cmd.asTypedList(72);
      final b = ByteData.view(t.buffer, t.offsetInBytes, 72);
      b.setUint8(0, opcode); // opcode
      b.setUint64(24, data.address, Endian.little); // addr
      b.setUint32(36, dwords * 4, Endian.little); // data_len
      b.setUint32(40, dwords, Endian.little); // cdw10
      b.setUint32(48, _cdw12(reg), Endian.little); // cdw12
      b.setUint32(52, cdw13, Endian.little); // cdw13
      b.setUint32(64, 1000, Endian.little); // timeout_ms
      final status = _ioctl(_fd, _adminCmd, cmd.cast());
      if (status < 0) throw NvmeException('ioctl falhou (errno ${_errno().value})');
      if (status != 0) {
        throw NvmeException('SSD recusou comando 0x${opcode.toRadixString(16)} no registrador '
            '0x${reg.toRadixString(16)} (status NVMe 0x${status.toRadixString(16)})');
      }
      return Uint8List.fromList(data.asTypedList(buf.length));
    } finally {
      calloc.free(cmd);
      calloc.free(data);
    }
  }

  @override
  Uint8List read(int reg, int len) => _admin(0xFA, reg, 0x82100000 | len, Uint8List(len));

  @override
  void write(int reg, List<int> data) {
    final flag = data.length == 1 ? 0x01100000 : 0x03100000;
    _admin(0xFB, reg, flag | data.length, Uint8List.fromList(data));
  }

  @override
  void close() => _close(_fd);
}

/// Backend de teste: simula o chip em memória (S20G_FAKE=1).
class FakeEneBus extends EneBus {
  final regs = <int, int>{EneReg.ident: 0x68, EneReg.ident + 1: 0x02, EneReg.mode: 1};
  final writes = <(int, List<int>)>[];

  @override
  Uint8List read(int reg, int len) => Uint8List.fromList([for (var i = 0; i < len; i++) regs[reg + i] ?? 0]);

  @override
  void write(int reg, List<int> data) {
    writes.add((reg, List.of(data)));
    for (var i = 0; i < data.length; i++) {
      regs[reg + i] = data[i] & 0xFF;
    }
  }
}
