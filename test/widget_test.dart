import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:s20g_rgb/src/protocol.dart';

class _FlakyBus extends EneBus {
  _FlakyBus(this.answers);
  final List<List<int>> answers;
  int reads = 0;

  @override
  Uint8List read(int reg, int len) => Uint8List.fromList(answers[reads++]);

  @override
  void write(int reg, List<int> data) {}
}

void main() {
  test('detecção responde 68 02', () {
    expect(S20gController(FakeEneBus()).detect(), isTrue);
  });

  test('modo direto grava 0x8100 (R,B,G), 0x8020 e aplica', () {
    final bus = FakeEneBus();
    S20gController(bus).apply(RgbState.solid(const Rgb(10, 20, 30)));
    expect(bus.writes.map((w) => w.$1), [EneReg.colorsDirect, EneReg.mode, EneReg.apply]);
    expect(bus.writes[0].$2.take(3), [10, 30, 20]);
    expect(bus.writes[0].$2.length, 24);
    expect(bus.writes[1].$2, [1, 0, 0, 0]);
    expect(bus.writes[2].$2, [1]);
  });

  test('efeito grava 0x8160 e [0, efeito, velocidade, direção]', () {
    final bus = FakeEneBus();
    final s = RgbState(effect: 7, colors: List.filled(ledCount, const Rgb(1, 2, 3)), speed: 2, direction: 1);
    S20gController(bus).apply(s);
    expect(bus.writes[0].$1, EneReg.colorsEffect);
    expect(bus.writes[1].$2, [0, 7, 2, 1]);
  });

  test('detecção tenta de novo quando o chip responde ff ff / 68 00', () {
    final bus = _FlakyBus([
      [0xff, 0xff],
      [0x68, 0x00],
      [0x68, 0x02],
    ]);
    expect(S20gController(bus).detect(), isTrue);
    expect(bus.reads, 3);
  });

  test('detecção desiste depois de 5 tentativas', () {
    final bus = _FlakyBus(List.filled(10, [0xff, 0xff]));
    expect(S20gController(bus).detect(), isFalse);
    expect(bus.reads, 5);
  });

  test('JSON ida e volta', () {
    final s = RgbState(effect: 5, colors: List.filled(ledCount, const Rgb(9, 8, 7)), speed: 0);
    expect(RgbState.fromJson(s.toJson()).toJson(), s.toJson());
  });
}
