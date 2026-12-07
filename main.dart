import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:video_player/video_player.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const TailscaleIptvApp());
}

class CanalIptv {
  final String nombre;
  final String url;
  final String grupo;

  const CanalIptv({
    required this.nombre,
    required this.url,
    this.grupo = 'General',
  });
}

class TailscaleIptvApp extends StatelessWidget {
  const TailscaleIptvApp({super.key});

  @override
  Widget build(BuildContext context) {
    return Shortcuts(
      shortcuts: <LogicalKeySet, Intent>{
        LogicalKeySet(LogicalKeyboardKey.select): const ActivateIntent(),
        LogicalKeySet(LogicalKeyboardKey.enter): const ActivateIntent(),
        LogicalKeySet(LogicalKeyboardKey.gameButtonA): const ActivateIntent(),
      },
      child: MaterialApp(
        title: 'Tailscale IPTV',
        debugShowCheckedModeBanner: false,
        theme: ThemeData.dark().copyWith(
          scaffoldBackgroundColor: const Color(0xFF090D16),
          colorScheme: const ColorScheme.dark(
            primary: Color(0xFF22D3EE),
            secondary: Color(0xFF38BDF8),
          ),
        ),
        home: const ReproductorTvPage(),
      ),
    );
  }
}

class ReproductorTvPage extends StatefulWidget {
  const ReproductorTvPage({super.key});

  @override
  State<ReproductorTvPage> createState() => _ReproductorTvPageState();
}

class _ReproductorTvPageState extends State<ReproductorTvPage> {
  VideoPlayerController? _controller;
  final TextEditingController _urlController = TextEditingController(
    text: 'http://100.64.0.10:8080/lista.m3u',
  );

  List<CanalIptv> _canales = [];
  int _indiceCanalActual = -1;
  bool _cargandoLista = false;
  bool _pantallaCompleta = false;
  bool _mostrarOverlay = true;
  String? _estadoError;

  @override
  void initState() {
    super.initState();
    _cargarListaM3U();
  }

  Future<void> _cargarListaM3U() async {
    final urlTexto = _urlController.text.trim();
    if (urlTexto.isEmpty) return;

    setState(() {
      _cargandoLista = true;
      _estadoError = null;
    });

    try {
      final respuesta = await http
          .get(Uri.parse(urlTexto))
          .timeout(const Duration(seconds: 12));

      if (respuesta.statusCode != 200) {
        throw Exception('HTTP ${respuesta.statusCode} al conectar con Tailscale');
      }

      final parseados = _parsearM3U(respuesta.body);
      if (parseados.isEmpty) {
        throw Exception('La lista no contiene canales válidos');
      }

      setState(() {
        _canales = parseados;
        _cargandoLista = false;
      });

      if (_indiceCanalActual < 0 || _indiceCanalActual >= _canales.length) {
        await _seleccionarCanal(0, autoFullscreen: false);
      }
    } catch (e) {
      setState(() {
        _cargandoLista = false;
        _estadoError = 'Error al obtener la lista: $e';
      });
    }
  }

  List<CanalIptv> _parsearM3U(String contenido) {
    final lineas = contenido.split(RegExp(r'\r?\n'));
    final List<CanalIptv> resultado = [];
    String nombrePendiente = 'Canal';
    String grupoPendiente = 'IPTV';

    for (final raw in lineas) {
      final linea = raw.trim();
      if (linea.isEmpty) continue;

      if (linea.startsWith('#EXTINF:')) {
        final matchGrupo = RegExp(r'group-title="([^"]*)"').firstMatch(linea);
        grupoPendiente = matchGrupo?.group(1) ?? 'IPTV';
        final partesComa = linea.split(',');
        nombrePendiente = partesComa.length > 1
            ? partesComa.sublist(1).join(',').trim()
            : 'Canal ${resultado.length + 1}';
      } else if (!linea.startsWith('#')) {
        resultado.add(
          CanalIptv(
            nombre: nombrePendiente,
            url: linea,
            grupo: grupoPendiente,
          ),
        );
        nombrePendiente = 'Canal ${resultado.length + 1}';
      }
    }
    return resultado;
  }

  Future<void> _seleccionarCanal(int indice, {bool? autoFullscreen}) async {
    if (indice < 0 || indice >= _canales.length) return;
    final canal = _canales[indice];

    setState(() {
      _indiceCanalActual = indice;
      _estadoError = null;
      if (autoFullscreen != null) {
        _pantallaCompleta = autoFullscreen;
      }
    });

    await _aplicarModoPantalla(_pantallaCompleta);

    final anterior = _controller;
    _controller = null;
    await anterior?.dispose();

    final nuevoController = VideoPlayerController.networkUrl(Uri.parse(canal.url));
    try {
      await nuevoController.initialize();
      await nuevoController.setPlayWhileBuffering(true);
      await nuevoController.play();
      if (!mounted) {
        await nuevoController.dispose();
        return;
      }
      setState(() {
        _controller = nuevoController;
      });
    } catch (e) {
      await nuevoController.dispose();
      if (!mounted) return;
      setState(() {
        _estadoError = 'No se pudo reproducir el canal: $e';
      });
    }
  }

  Future<void> _cambiarCanalRelativo(int delta) async {
    if (_canales.isEmpty) return;
    final actual = _indiceCanalActual < 0 ? 0 : _indiceCanalActual;
    final siguiente = (actual + delta) % _canales.length;
    final normalizado = siguiente < 0 ? _canales.length - 1 : siguiente;
    await _seleccionarCanal(normalizado);
  }

  Future<void> _alternarPantallaCompleta() async {
    final nuevoEstado = !_pantallaCompleta;
    setState(() {
      _pantallaCompleta = nuevoEstado;
      _mostrarOverlay = !nuevoEstado;
    });
    await _aplicarModoPantalla(nuevoEstado);
  }

  Future<void> _aplicarModoPantalla(bool completa) async {
    if (completa) {
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    } else {
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
  }

  KeyEventResult _manejarTeclaMando(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;

    final key = event.logicalKey;
    if (_pantallaCompleta) {
      if (key == LogicalKeyboardKey.arrowUp ||
          key == LogicalKeyboardKey.channelUp) {
        _cambiarCanalRelativo(-1);
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.arrowDown ||
          key == LogicalKeyboardKey.channelDown) {
        _cambiarCanalRelativo(1);
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.select ||
          key == LogicalKeyboardKey.enter ||
          key == LogicalKeyboardKey.escape ||
          key == LogicalKeyboardKey.goBack) {
        setState(() => _mostrarOverlay = !_mostrarOverlay);
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  @override
  void dispose() {
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    _urlController.dispose();
    _controller?.dispose();
    super.dispose();
  }

  Widget _construirVisorVideo() {
    final ctrl = _controller;
    if (ctrl == null || !ctrl.value.isInitialized) {
      return const Center(
        child: CircularProgressIndicator(),
      );
    }
    return Center(
      child: AspectRatio(
        aspectRatio: ctrl.value.aspectRatio > 0 ? ctrl.value.aspectRatio : 16 / 9,
        child: VideoPlayer(ctrl),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final canalActual = (_indiceCanalActual >= 0 && _indiceCanalActual < _canales.length)
        ? _canales[_indiceCanalActual]
        : null;

    return Focus(
      autofocus: true,
      onKeyEvent: _manejarTeclaMando,
      child: Scaffold(
        body: _pantallaCompleta
            ? _buildVistaCompleta(canalActual)
            : _buildVistaPrincipal(canalActual),
      ),
    );
  }

  Widget _buildVistaCompleta(CanalIptv? canalActual) {
    return Stack(
      fit: StackFit.expand,
      children: [
        _construirVisorVideo(),
        if (_mostrarOverlay) ...[
          Positioned(
            top: 24,
            left: 24,
            right: 24,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.75),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    canalActual != null
                        ? '${canalActual.nombre}  •  ${canalActual.grupo}'
                        : 'Sin canal seleccionado',
                    style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                  ),
                ),
                Row(
                  children: [
                    _BotonTvFocusable(
                      label: 'Canal -',
                      onPressed: () => _cambiarCanalRelativo(-1),
                    ),
                    const SizedBox(width: 10),
                    _BotonTvFocusable(
                      label: 'Canal +',
                      onPressed: () => _cambiarCanalRelativo(1),
                    ),
                    const SizedBox(width: 10),
                    _BotonTvFocusable(
                      label: 'Salir completa',
                      onPressed: _alternarPantallaCompleta,
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildVistaPrincipal(CanalIptv? canalActual) {
    return SafeArea(
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _urlController,
                    decoration: const InputDecoration(
                      labelText: 'URL M3U en servidor Tailscale',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                    onSubmitted: (_) => _cargarListaM3U(),
                  ),
                ),
                const SizedBox(width: 10),
                _BotonTvFocusable(
                  label: _cargandoLista ? 'Cargando...' : 'Cargar',
                  onPressed: _cargandoLista ? null : _cargarListaM3U,
                ),
              ],
            ),
          ),
          if (_estadoError != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              child: Text(
                _estadoError!,
                style: const TextStyle(color: Colors.amberAccent),
              ),
            ),
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final esAncho = constraints.maxWidth > 760;
                final reproductorWidget = Column(
                  children: [
                    Expanded(
                      child: Container(
                        margin: const EdgeInsets.symmetric(horizontal: 12),
                        decoration: BoxDecoration(
                          color: Colors.black,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        clipBehavior: Clip.antiAlias,
                        child: _construirVisorVideo(),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.all(12),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              canalActual?.nombre ?? 'Selecciona un canal de la lista',
                              style: const TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.bold,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          _BotonTvFocusable(
                            label: 'Anterior',
                            onPressed: () => _cambiarCanalRelativo(-1),
                          ),
                          const SizedBox(width: 8),
                          _BotonTvFocusable(
                            label: 'Siguiente',
                            onPressed: () => _cambiarCanalRelativo(1),
                          ),
                          const SizedBox(width: 8),
                          _BotonTvFocusable(
                            label: 'Pantalla completa',
                            onPressed: _alternarPantallaCompleta,
                          ),
                        ],
                      ),
                    ),
                  ],
                );

                final listaCanalesWidget = ListView.builder(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  itemCount: _canales.length,
                  itemBuilder: (context, index) {
                    final canal = _canales[index];
                    final activo = index == _indiceCanalActual;
                    return _TarjetaCanalTv(
                      nombre: canal.nombre,
                      grupo: canal.grupo,
                      activo: activo,
                      onSelect: () => _seleccionarCanal(index),
                    );
                  },
                );

                if (esAncho) {
                  return Row(
                    children: [
                      Expanded(flex: 7, child: reproductorWidget),
                      Expanded(flex: 3, child: listaCanalesWidget),
                    ],
                  );
                }

                return Column(
                  children: [
                    Expanded(flex: 5, child: reproductorWidget),
                    Expanded(flex: 5, child: listaCanalesWidget),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _BotonTvFocusable extends StatefulWidget {
  final String label;
  final VoidCallback? onPressed;

  const _BotonTvFocusable({
    required this.label,
    required this.onPressed,
  });

  @override
  State<_BotonTvFocusable> createState() => _BotonTvFocusableState();
}

class _BotonTvFocusableState extends State<_BotonTvFocusable> {
  bool _tieneFoco = false;

  @override
  Widget build(BuildContext context) {
    return Focus(
      onFocusChange: (hasFocus) => setState(() => _tieneFoco = hasFocus),
      onKeyEvent: (node, event) {
        if (event is KeyDownEvent &&
            (event.logicalKey == LogicalKeyboardKey.select ||
                event.logicalKey == LogicalKeyboardKey.enter)) {
          widget.onPressed?.call();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: AnimatedScale(
        scale: _tieneFoco ? 1.06 : 1.0,
        duration: const Duration(milliseconds: 120),
        child: ElevatedButton(
          onPressed: widget.onPressed,
          style: ElevatedButton.styleFrom(
            backgroundColor: _tieneFoco
                ? const Color(0xFF22D3EE)
                : const Color(0xFF1E293B),
            foregroundColor: _tieneFoco ? Colors.black : Colors.white,
            side: BorderSide(
              color: _tieneFoco ? Colors.white : Colors.transparent,
              width: 2,
            ),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          ),
          child: Text(widget.label),
        ),
      ),
    );
  }
}

class _TarjetaCanalTv extends StatefulWidget {
  final String nombre;
  final String grupo;
  final bool activo;
  final VoidCallback onSelect;

  const _TarjetaCanalTv({
    required this.nombre,
    required this.grupo,
    required this.activo,
    required this.onSelect,
  });

  @override
  State<_TarjetaCanalTv> createState() => _TarjetaCanalTvState();
}

class _TarjetaCanalTvState extends State<_TarjetaCanalTv> {
  bool _tieneFoco = false;

  @override
  Widget build(BuildContext context) {
    final resaltado = _tieneFoco || widget.activo;
    return Focus(
      onFocusChange: (hasFocus) => setState(() => _tieneFoco = hasFocus),
      onKeyEvent: (node, event) {
        if (event is KeyDownEvent &&
            (event.logicalKey == LogicalKeyboardKey.select ||
                event.logicalKey == LogicalKeyboardKey.enter)) {
          widget.onSelect();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        margin: const EdgeInsets.only(bottom: 8),
        decoration: BoxDecoration(
          color: _tieneFoco
              ? const Color(0xFF164E63)
              : widget.activo
                  ? const Color(0xFF0F172A)
                  : const Color(0xFF111827),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: _tieneFoco
                ? const Color(0xFF22D3EE)
                : widget.activo
                    ? const Color(0xFF38BDF8)
                    : Colors.white12,
            width: _tieneFoco ? 2.5 : 1,
          ),
        ),
        child: ListTile(
          onTap: widget.onSelect,
          leading: Icon(
            widget.activo ? Icons.play_circle_filled : Icons.live_tv,
            color: resaltado ? const Color(0xFF22D3EE) : Colors.white70,
          ),
          title: Text(
            widget.nombre,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontWeight: resaltado ? FontWeight.bold : FontWeight.normal,
            ),
          ),
          subtitle: Text(
            widget.grupo,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 12, color: Colors.white60),
          ),
        ),
      ),
    );
  }
}




   
   
   
                         