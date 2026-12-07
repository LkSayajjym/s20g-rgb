import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import 'src/helper_client.dart';
import 'src/protocol.dart';
import 'src/state_store.dart';

void main() => runApp(const S20gApp());

// Paleta neutra (fundo igual ao do app do Claude, tirado de um print).
const _bg = Color(0xFF1F1F1F);
const _card = Color(0xFF282828);
const _raised = Color(0xFF323232);
const _line = Color(0xFF3A3A3A);
const _text = Color(0xFFEDEDED);
const _muted = Color(0xFF9A9A9A);

class S20gApp extends StatelessWidget {
  const S20gApp({super.key});

  @override
  Widget build(BuildContext context) {
    const scheme = ColorScheme.dark(
      primary: _text,
      onPrimary: _bg,
      secondary: _muted,
      onSecondary: _bg,
      surface: _bg,
      onSurface: _text,
      onSurfaceVariant: _muted,
      surfaceContainerLowest: _bg,
      surfaceContainerLow: _card,
      surfaceContainer: _card,
      surfaceContainerHigh: _raised,
      surfaceContainerHighest: _raised,
      outline: _line,
      outlineVariant: _line,
      secondaryContainer: _raised,
      onSecondaryContainer: _text,
      tertiaryContainer: Color(0xFF3A3326),
      onTertiaryContainer: Color(0xFFE8DCC4),
      errorContainer: Color(0xFF4A2626),
      surfaceTint: Colors.transparent,
    );
    return MaterialApp(
      title: 'S20G RGB',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: scheme,
        scaffoldBackgroundColor: _bg,
        useMaterial3: true,
        cardTheme: const CardThemeData(
          color: _card,
          elevation: 0,
          margin: EdgeInsets.zero,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.all(Radius.circular(14)),
            side: BorderSide(color: Color(0xFF303030)),
          ),
        ),
        dividerTheme: const DividerThemeData(color: Color(0xFF303030), space: 1, thickness: 1),
        switchTheme: SwitchThemeData(
          thumbColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? _bg : _muted),
          trackColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? _text : _raised),
          trackOutlineColor: WidgetStateProperty.resolveWith(
              (s) => s.contains(WidgetState.selected) ? _text : _line),
        ),
        snackBarTheme: const SnackBarThemeData(
          backgroundColor: _raised,
          contentTextStyle: TextStyle(color: _text),
        ),
        tooltipTheme: const TooltipThemeData(
          decoration: BoxDecoration(color: _raised, borderRadius: BorderRadius.all(Radius.circular(6))),
          textStyle: TextStyle(color: _text),
        ),
      ),
      home: const HomePage(),
    );
  }
}

Color toColor(Rgb c) => Color.fromARGB(255, c.r, c.g, c.b);
Rgb fromColor(Color c) => Rgb((c.r * 255).round(), (c.g * 255).round(), (c.b * 255).round());
String hexOf(Rgb c) => [c.r, c.g, c.b].map((v) => v.toRadixString(16).padLeft(2, '0')).join().toUpperCase();

enum Conn { idle, connecting, ready, notFound, error }

class HomePage extends StatefulWidget {
  const HomePage({super.key});
  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  HelperClient? _helper;
  Conn _conn = Conn.idle;
  String _model = '';
  String _pci = '';
  bool _chipOk = true;
  String? _error;

  RgbState _state = StateStore.load() ?? RgbState.solid(const Rgb(0, 0, 255));
  // Último estado enviado com sucesso ao SSD (ou o salvo da sessão anterior). É o que o boot grava.
  RgbState? _applied = StateStore.load();
  final Set<int> _selected = {for (var i = 0; i < ledCount; i++) i};
  bool _live = false;
  bool _boot = false;
  bool _busy = false;

  Timer? _debounce;
  bool _applying = false;
  ({RgbState state, bool quiet})? _queued;

  @override
  void dispose() {
    _debounce?.cancel();
    _helper?.dispose();
    super.dispose();
  }

  void _toast(String msg, {bool error = false}) {
    final cs = Theme.of(context).colorScheme;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(msg),
        backgroundColor: error ? cs.errorContainer : null,
        behavior: SnackBarBehavior.floating,
        duration: Duration(seconds: error ? 6 : 2),
      ));
  }

  Future<void> _connect() async {
    setState(() {
      _conn = Conn.connecting;
      _error = null;
    });
    try {
      _helper?.dispose();
      _helper = null;
      final h = await HelperClient.start();
      _helper = h; // atribui já, para que dispose() o encerre mesmo se detect() falhar
      final d = await h.detect();
      if (!mounted) return;
      _model = d.model;
      _pci = d.pci;
      if (!d.found) {
        h.dispose(); // não deixa um processo root aberto sem uso
        _helper = null;
        setState(() => _conn = Conn.notFound);
        return;
      }
      _boot = await h.bootStatus();
      if (!mounted) return;
      setState(() {
        _conn = Conn.ready;
        _chipOk = d.chip;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _conn = Conn.error;
        _error = '$e';
      });
    }
  }

  void _update(RgbState s) {
    setState(() => _state = s);
    if (_live) {
      _debounce?.cancel();
      _debounce = Timer(const Duration(milliseconds: 120), () => _apply(s, quiet: true));
    }
  }

  /// Aplica coalescendo: se já há uma escrita em andamento, só a última pendente é enviada.
  Future<void> _apply(RgbState s, {bool quiet = false}) async {
    final h = _helper;
    if (h == null || _conn != Conn.ready) return;
    // Pedido explícito (Aplicar/Desligar): descarta a aplicação automática agendada,
    // senão ela reenviaria a cor anterior logo depois.
    if (!quiet) _debounce?.cancel();
    if (_applying) {
      // Um pedido explícito (Aplicar/Desligar) mantém o aviso mesmo se substituir um automático.
      _queued = (state: s, quiet: quiet && (_queued?.quiet ?? true));
      return;
    }
    _applying = true;
    var failed = false;
    try {
      await h.apply(s);
      StateStore.save(s);
      _applied = s;
      if (mounted && !quiet) _toast('Aplicado');
    } catch (e) {
      failed = true;
      if (!mounted) return;
      _toast('Erro ao aplicar: $e', error: true);
      if (!h.isAlive) setState(() => _conn = Conn.error);
    } finally {
      _applying = false;
      final q = _queued;
      _queued = null;
      // Depois de uma falha, descarta o pedido da fila: ele falharia igual e repetiria o aviso.
      if (q != null && !failed) unawaited(_apply(q.state, quiet: q.quiet));
    }
  }

  Future<void> _setBoot(bool on) async {
    final h = _helper;
    if (h == null) return;
    setState(() => _busy = true);
    try {
      if (on) {
        final applied = _applied;
        if (applied == null) {
          if (mounted) _toast('Aplique uma cor antes de ativar a restauração', error: true);
          return;
        }
        await h.bootInstall(applied);
        if (mounted) _toast('A última cor aplicada será reaplicada ao ligar o PC');
      } else {
        await h.bootRemove();
        if (mounted) _toast('Serviço de inicialização removido');
      }
      _boot = on;
    } catch (e) {
      if (!mounted) return;
      _toast('Erro: $e', error: true);
      if (!h.isAlive) setState(() => _conn = Conn.error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _setColor(Rgb c) {
    final colors = [for (var i = 0; i < ledCount; i++) _selected.contains(i) ? c : _state.colors[i]];
    _update(_state.copyWith(colors: colors));
  }

  Rgb get _editColor => _state.colors[_selected.isEmpty ? 0 : (_selected.toList()..sort()).first];

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: switch (_conn) {
        Conn.ready => _buildEditor(context),
        _ => _buildConnect(context),
      },
    );
  }

  Widget _buildConnect(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final (icon, title, body) = switch (_conn) {
      Conn.connecting => (Icons.hourglass_top, 'Conectando…', 'Digite sua senha na janela do sistema.'),
      Conn.notFound => (
          Icons.search_off,
          'SSD não suportado',
          'Este app é para o XPG Spectrix S20G (controlador Realtek 10ec:5765).\n'
              'Encontrado: "$_model" ($_pci).'
        ),
      Conn.error => (Icons.error_outline, 'Não foi possível conectar', _error ?? ''),
      _ => (
          Icons.memory,
          'Conectar ao SSD',
          'O controle do RGB precisa de permissão de administrador para enviar comandos ao NVMe.\n'
              'Você digita a senha uma vez; ela vale enquanto o app estiver aberto.'
        ),
    };
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: Card(
          child: Padding(
            padding: const EdgeInsets.all(28),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Icon(icon, size: 48, color: cs.primary),
              const SizedBox(height: 16),
              Text(title, style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 8),
              Text(body, textAlign: TextAlign.center),
              const SizedBox(height: 20),
              if (_conn == Conn.connecting)
                const CircularProgressIndicator()
              else
                FilledButton.icon(
                  onPressed: _connect,
                  icon: const Icon(Icons.link),
                  label: Text(_conn == Conn.idle ? 'Conectar' : 'Tentar de novo'),
                ),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _buildEditor(BuildContext context) {
    final effect = effectById(_state.effect);
    final tt = Theme.of(context).textTheme;
    final allSelected = _selected.length == ledCount;
    final selLabel = allSelected
        ? 'Todos os LEDs'
        : 'LED ${(_selected.toList()..sort()).map((i) => i + 1).join(', ')} · Ctrl+clique para somar';

    final leds = _Section(
      title: 'LEDs',
      subtitle: selLabel,
      trailing: SegmentedButton<bool>(
        showSelectedIcon: false,
        style: const ButtonStyle(visualDensity: VisualDensity.compact),
        segments: const [
          ButtonSegment(value: true, label: Text('Todos')),
          ButtonSegment(value: false, label: Text('Individual')),
        ],
        selected: {allSelected},
        onSelectionChanged: (v) => setState(() {
          _selected.clear();
          if (v.first) {
            _selected.addAll(List.generate(ledCount, (i) => i));
          } else {
            _selected.add(0);
          }
        }),
      ),
      child: LedStrip(
        state: _state,
        selected: _selected,
        onTap: (i) => setState(() {
          if (HardwareKeyboard.instance.isControlPressed) {
            // Ctrl+clique alterna o LED na seleção (inclusive a partir de "Todos"), sem esvaziá-la.
            _selected.contains(i) ? (_selected.length > 1 ? _selected.remove(i) : null) : _selected.add(i);
          } else {
            _selected
              ..clear()
              ..add(i);
          }
        }),
      ),
    );

    final effectSection = _Section(
      title: 'Efeito',
      child: GridView(
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
          maxCrossAxisExtent: 170,
          mainAxisExtent: 40,
          crossAxisSpacing: 8,
          mainAxisSpacing: 8,
        ),
        children: [
          for (final e in effects)
            _EffectTile(
              label: e.name,
              selected: e.id == _state.effect,
              onTap: () => _update(_state.copyWith(effect: e.id)),
            ),
        ],
      ),
    );

    final animation = _Section(
      title: 'Animação',
      child: !effect.speed && !effect.direction
          ? Text('${effect.name} não tem ajustes de animação.', style: tt.bodyMedium?.copyWith(color: _muted))
          : Wrap(spacing: 32, runSpacing: 16, children: [
              if (effect.speed)
                _Labeled(
                  'Velocidade',
                  SegmentedButton<int>(
                    showSelectedIcon: false,
                    segments: const [
                      ButtonSegment(value: 0, label: Text('Rápida')),
                      ButtonSegment(value: 1, label: Text('Média')),
                      ButtonSegment(value: 2, label: Text('Lenta')),
                    ],
                    selected: {_state.speed},
                    onSelectionChanged: (v) => _update(_state.copyWith(speed: v.first)),
                  ),
                ),
              if (effect.direction)
                _Labeled(
                  'Direção',
                  SegmentedButton<int>(
                    showSelectedIcon: false,
                    segments: const [
                      ButtonSegment(value: 0, icon: Icon(Icons.arrow_forward, size: 18)),
                      ButtonSegment(value: 1, icon: Icon(Icons.arrow_back, size: 18)),
                    ],
                    selected: {_state.direction},
                    onSelectionChanged: (v) => _update(_state.copyWith(direction: v.first)),
                  ),
                ),
            ]),
    );

    final boot = _Section(
      title: 'Inicialização',
      child: Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Restaurar a cor ao ligar o PC'),
            const SizedBox(height: 2),
            Text('Um serviço do systemd reaplica o estado salvo.',
                style: tt.bodySmall?.copyWith(color: _muted)),
            if (_boot)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: TextButton.icon(
                  style: TextButton.styleFrom(padding: EdgeInsets.zero, foregroundColor: _text),
                  onPressed: _busy ? null : () => _setBoot(true),
                  icon: const Icon(Icons.save_outlined, size: 18),
                  label: const Text('Salvar estado atual'),
                ),
              ),
          ]),
        ),
        Switch(value: _boot, onChanged: _busy ? null : _setBoot),
      ]),
    );

    final color = _Section(
      title: 'Cor',
      subtitle: effect.usesColors ? selLabel : null,
      child: effect.usesColors
          ? ColorEditor(key: ValueKey(_selected.join(',')), color: _editColor, onChanged: _setColor)
          : Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Row(children: [
                const Icon(Icons.auto_awesome_outlined, size: 18, color: _muted),
                const SizedBox(width: 10),
                Expanded(
                  child: Text('${effect.name} usa as próprias cores.',
                      style: tt.bodyMedium?.copyWith(color: _muted)),
                ),
              ]),
            ),
    );

    const gap = SizedBox(height: 16, width: 16);

    return LayoutBuilder(builder: (context, box) {
      final wide = box.maxWidth > 880;
      final body = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (!_chipOk) ...[
          Card(
            color: Theme.of(context).colorScheme.tertiaryContainer,
            child: const ListTile(
              leading: Icon(Icons.info_outline),
              title: Text('O chip de LED não confirmou a detecção (68 02)'),
              subtitle: Text('As escritas costumam funcionar mesmo assim. Se a cor não mudar, reinicie o PC.'),
            ),
          ),
          gap,
        ],
        leds,
        gap,
        if (wide)
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(child: Column(children: [effectSection, gap, animation, gap, boot])),
            gap,
            SizedBox(width: 380, child: color),
          ])
        else ...[effectSection, gap, color, gap, animation, gap, boot],
      ]);

      return Column(children: [
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
            child: Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 1120), child: body)),
          ),
        ),
        Container(
          decoration: const BoxDecoration(border: Border(top: BorderSide(color: Color(0xFF303030)))),
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
          child: Row(children: [
            Switch(
                value: _live,
                onChanged: (v) {
                  if (!v) _debounce?.cancel();
                  setState(() => _live = v);
                }),
            const SizedBox(width: 10),
            const Text('Aplicar enquanto edita'),
            const Spacer(),
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(foregroundColor: _text, side: const BorderSide(color: _line)),
              onPressed: () {
                final s = RgbState.solid(Rgb.off);
                setState(() => _state = s);
                _apply(s);
              },
              icon: const Icon(Icons.power_settings_new, size: 18),
              label: const Text('Desligar'),
            ),
            const SizedBox(width: 10),
            FilledButton.icon(
              onPressed: () => _apply(_state),
              icon: const Icon(Icons.check, size: 18),
              label: const Text('Aplicar'),
            ),
          ]),
        ),
      ]);
    });
  }
}

class _Section extends StatelessWidget {
  const _Section({required this.title, required this.child, this.subtitle, this.trailing});
  final String title;
  final String? subtitle;
  final Widget child;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final tt = Theme.of(context).textTheme;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(title, style: tt.titleSmall?.copyWith(fontWeight: FontWeight.w600)),
                if (subtitle != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(subtitle!, style: tt.bodySmall?.copyWith(color: _muted)),
                  ),
              ]),
            ),
            ?trailing,
          ]),
          const SizedBox(height: 14),
          child,
        ]),
      ),
    );
  }
}

class _Labeled extends StatelessWidget {
  const _Labeled(this.label, this.child);
  final String label;
  final Widget child;

  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(label, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: _muted)),
        const SizedBox(height: 8),
        child,
      ]);
}

class _EffectTile extends StatelessWidget {
  const _EffectTile({required this.label, required this.selected, required this.onTap});
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected ? _text : _raised,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Center(
          child: Text(
            label,
            style: TextStyle(
              color: selected ? _bg : _text,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
              fontSize: 13,
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Prévia animada dos 8 LEDs (aproximação dos efeitos do chip).

class LedStrip extends StatefulWidget {
  const LedStrip({super.key, required this.state, required this.selected, required this.onTap});
  final RgbState state;
  final Set<int> selected;
  final ValueChanged<int> onTap;

  @override
  State<LedStrip> createState() => _LedStripState();
}

class _LedStripState extends State<LedStrip> with SingleTickerProviderStateMixin {
  late final Ticker _ticker;
  double _t = 0;
  double _offset = 0;

  @override
  void initState() {
    super.initState();
    // Ticker.start() recomeça o tempo do zero; _offset guarda o que já passou,
    // para a animação continuar de onde parou ao voltar de um efeito estático.
    _ticker = createTicker((d) => setState(() => _t = _offset + d.inMicroseconds / 1e6));
    _syncTicker();
  }

  // Direto (0) e Static (1) não se mexem: sem animação, sem redesenhar a cada quadro.
  void _syncTicker() {
    final animated = widget.state.effect > 1;
    if (animated && !_ticker.isActive) _ticker.start();
    if (!animated && _ticker.isActive) {
      _ticker.stop();
      _offset = _t;
    }
  }

  @override
  void didUpdateWidget(LedStrip old) {
    super.didUpdateWidget(old);
    _syncTicker();
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }

  Color _hue(double h, [double v = 1]) => HSVColor.fromAHSV(1, (h % 1) * 360, 1, v.clamp(0, 1)).toColor();
  Color _scale(Rgb c, double k) => toColor(Rgb((c.r * k).round(), (c.g * k).round(), (c.b * k).round()));

  Color _ledColor(int i) {
    final s = widget.state;
    final period = const [1.2, 2.0, 3.2][s.speed];
    final p = _t / period;
    final pos = s.direction == 0 ? i : ledCount - 1 - i;
    final c = s.colors[i];
    double comet(double head) {
      final d = (head - pos) % ledCount; // em Dart, % com divisor positivo nunca é negativo
      return math.pow(0.45, d).toDouble();
    }

    switch (s.effect) {
      case 0 || 1:
        return toColor(c);
      case 2:
        return _scale(c, 0.5 - 0.5 * math.cos(p * 2 * math.pi));
      case 3:
        return (p * 4) % 1 < 0.5 ? toColor(c) : Colors.black;
      case 4:
        return _hue(p / 4);
      case 5:
        return _hue(p / 2 + pos / ledCount);
      case 6:
        return _hue(p / 4, 0.5 - 0.5 * math.cos(p * 2 * math.pi));
      case 7:
        return _scale(c, comet((p * ledCount) % ledCount));
      case 8:
        return _hue(p / 3, comet((p * ledCount) % ledCount));
      case 9:
        return ((p * ledCount).floor() % ledCount) == pos ? toColor(c) : Colors.black;
      case 10:
        return ((p * ledCount).floor() % ledCount) == pos ? _hue(p / 3) : Colors.black;
      case 11:
        return _hue(p / 6 + pos / (ledCount * 2));
      case 12:
        final x = (math.sin(p * math.pi) * 0.5 + 0.5) * (ledCount - 1);
        return _hue(p / 5, math.max(0, 1 - (x - pos).abs() / 1.5));
      case 13:
        // Depende só do tempo (não da taxa de quadros): cada LED tem ciclos com fase própria
        // e acende em cerca de 1 a cada 3 ciclos, apagando aos poucos.
        final x = p * 1.5 + i * 0.618;
        final cycle = x.floor();
        final lit = ((cycle * 7919 + i * 104729) % 3) == 0;
        return _scale(c, lit ? 1 - (x - cycle) : 0);
      default:
        return toColor(c);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final individual = widget.selected.length < ledCount;
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 22, horizontal: 16),
      decoration: BoxDecoration(
        color: const Color(0xFF181818),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: cs.outlineVariant),
      ),
      child: Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
        for (var i = 0; i < ledCount; i++)
          MouseRegion(
            cursor: SystemMouseCursors.click,
            child: GestureDetector(
              onTap: () => widget.onTap(i),
              child: Column(children: [
                Container(
                  width: 52,
                  height: 52,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: _ledColor(i),
                    border: Border.all(
                      color: individual && widget.selected.contains(i) ? _text : Colors.white12,
                      width: individual && widget.selected.contains(i) ? 2.5 : 1,
                    ),
                    boxShadow: [BoxShadow(color: _ledColor(i).withValues(alpha: 0.55), blurRadius: 18)],
                  ),
                ),
                const SizedBox(height: 8),
                Text('${i + 1}',
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: individual && widget.selected.contains(i) ? _text : _muted)),
              ]),
            ),
          ),
      ]),
    );
  }
}

// ---------------------------------------------------------------------------
// Editor de cor: HSV + RGB + hex + paleta.

class ColorEditor extends StatefulWidget {
  const ColorEditor({super.key, required this.color, required this.onChanged});
  final Rgb color;
  final ValueChanged<Rgb> onChanged;

  @override
  State<ColorEditor> createState() => _ColorEditorState();
}

class _ColorEditorState extends State<ColorEditor> {
  late HSVColor _hsv;
  late final TextEditingController _hex;

  static const _palette = [
    Rgb(255, 0, 0), Rgb(255, 80, 0), Rgb(255, 200, 0), Rgb(0, 255, 0), Rgb(0, 255, 180), //
    Rgb(0, 160, 255), Rgb(0, 0, 255), Rgb(140, 0, 255), Rgb(255, 0, 200), Rgb(255, 255, 255),
  ];

  @override
  void initState() {
    super.initState();
    _hsv = HSVColor.fromColor(toColor(widget.color));
    _hex = TextEditingController(text: hexOf(widget.color));
  }

  @override
  void didUpdateWidget(ColorEditor old) {
    super.didUpdateWidget(old);
    if (fromColor(_hsv.toColor()) != widget.color) {
      _hsv = HSVColor.fromColor(toColor(widget.color));
      _hex.text = hexOf(widget.color);
    }
  }

  @override
  void dispose() {
    _hex.dispose();
    super.dispose();
  }

  void _emitHsv(HSVColor h) {
    setState(() => _hsv = h);
    final c = fromColor(h.toColor());
    _hex.text = hexOf(c);
    widget.onChanged(c);
  }

  /// Aceita 6 dígitos (RRGGBB) ou 3 (RGB, como no CSS); qualquer outra coisa volta ao valor atual.
  void _submitHex(String s) {
    if (s.length == 3) s = s.split('').map((d) => '$d$d').join();
    if (s.length != 6) {
      _hex.text = hexOf(fromColor(_hsv.toColor()));
      return;
    }
    final v = int.parse(s, radix: 16);
    final c = Rgb(v >> 16 & 0xFF, v >> 8 & 0xFF, v & 0xFF);
    if (c != widget.color) _emitRgb(c);
  }

  void _emitRgb(Rgb c) {
    setState(() => _hsv = HSVColor.fromColor(toColor(c)));
    _hex.text = hexOf(c);
    widget.onChanged(c);
  }

  Widget _slider(String label, double v, double max, ValueChanged<double> f, Gradient g) {
    return Row(children: [
      SizedBox(width: 80, child: Text(label, style: const TextStyle(color: _muted))),
      Expanded(
        child: Container(
          height: 20,
          decoration: BoxDecoration(gradient: g, borderRadius: BorderRadius.circular(10)),
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 0,
              activeTrackColor: Colors.transparent,
              inactiveTrackColor: Colors.transparent,
              thumbColor: Colors.white,
              overlayShape: SliderComponentShape.noOverlay,
            ),
            child: Slider(value: v.clamp(0, max), max: max, onChanged: f),
          ),
        ),
      ),
      SizedBox(width: 40, child: Text(v.round().toString(), textAlign: TextAlign.right, style: const TextStyle(color: _muted))),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final c = fromColor(_hsv.toColor());
    final full = HSVColor.fromAHSV(1, _hsv.hue, 1, 1).toColor();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        Container(
          width: 56,
          height: 56,
          decoration: BoxDecoration(
            color: toColor(c),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: Colors.white12),
          ),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: TextField(
            controller: _hex,
            style: const TextStyle(fontFeatures: [FontFeature.tabularFigures()], letterSpacing: 1),
            decoration: const InputDecoration(
              prefixText: '#  ',
              labelText: 'Hex',
              isDense: true,
              border: OutlineInputBorder(),
              enabledBorder: OutlineInputBorder(borderSide: BorderSide(color: _line)),
            ),
            inputFormatters: [
              FilteringTextInputFormatter.allow(RegExp('[0-9a-fA-F]')),
              LengthLimitingTextInputFormatter(6),
            ],
            onSubmitted: _submitHex,
            // Clicar fora também confirma, em vez de descartar o que foi digitado.
            onTapOutside: (_) {
              _submitHex(_hex.text);
              FocusManager.instance.primaryFocus?.unfocus();
            },
          ),
        ),
      ]),
      const SizedBox(height: 20),
      _slider('Matiz', _hsv.hue, 360, (v) => _emitHsv(_hsv.withHue(v)),
          LinearGradient(colors: [for (var h = 0; h <= 360; h += 60) HSVColor.fromAHSV(1, h.toDouble(), 1, 1).toColor()])),
      const SizedBox(height: 12),
      _slider('Saturação', _hsv.saturation * 100, 100, (v) => _emitHsv(_hsv.withSaturation(v / 100)),
          LinearGradient(colors: [Colors.white, full])),
      const SizedBox(height: 12),
      _slider('Brilho', _hsv.value * 100, 100, (v) => _emitHsv(_hsv.withValue(v / 100)),
          LinearGradient(colors: [Colors.black, full])),
      const Padding(padding: EdgeInsets.symmetric(vertical: 16), child: Divider()),
      _slider('R', c.r.toDouble(), 255, (v) => _emitRgb(Rgb(v.round(), c.g, c.b)),
          LinearGradient(colors: [toColor(Rgb(0, c.g, c.b)), toColor(Rgb(255, c.g, c.b))])),
      const SizedBox(height: 12),
      _slider('G', c.g.toDouble(), 255, (v) => _emitRgb(Rgb(c.r, v.round(), c.b)),
          LinearGradient(colors: [toColor(Rgb(c.r, 0, c.b)), toColor(Rgb(c.r, 255, c.b))])),
      const SizedBox(height: 12),
      _slider('B', c.b.toDouble(), 255, (v) => _emitRgb(Rgb(c.r, c.g, v.round())),
          LinearGradient(colors: [toColor(Rgb(c.r, c.g, 0)), toColor(Rgb(c.r, c.g, 255))])),
      const SizedBox(height: 20),
      Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
        for (final p in _palette)
          Tooltip(
            message: '#${hexOf(p)}',
            child: InkWell(
              onTap: () => _emitRgb(p),
              customBorder: const CircleBorder(),
              child: Container(
                width: 24,
                height: 24,
                decoration: BoxDecoration(
                  color: toColor(p),
                  shape: BoxShape.circle,
                  border: Border.all(color: p == c ? _text : Colors.white12, width: p == c ? 2 : 1),
                ),
              ),
            ),
          ),
      ]),
    ]);
  }
}
