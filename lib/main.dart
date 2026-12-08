import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player/video_player.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const IptvTailscaleApp());
}

class CanalIptv {
  final String nombre;
  final String url;
  final String? grupo;
  final String? epgId;
  final String? epgNombre;

  const CanalIptv({
    required this.nombre,
    required this.url,
    this.grupo,
    this.epgId,
    this.epgNombre,
  });
}

class EpgPrograma {
  final DateTime inicio;
  final DateTime fin;
  final String titulo;
  final String? descripcion;

  const EpgPrograma({required this.inicio, required this.fin, required this.titulo, this.descripcion});
}

class IptvTailscaleApp extends StatelessWidget {
  const IptvTailscaleApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'IPTV Tailscale',
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark().copyWith(
        scaffoldBackgroundColor: const Color(0xFF0D1117),
        colorScheme: const ColorScheme.dark(
          primary: Color(0xFF2F81F7),
          secondary: Color(0xFF58A6FF),
          surface: Color(0xFF161B22),
        ),
      ),
      home: const PantallaIptvPrincipal(),
    );
  }
}

class PantallaIptvPrincipal extends StatefulWidget {
  const PantallaIptvPrincipal({super.key});

  @override
  State<PantallaIptvPrincipal> createState() => _PantallaIptvPrincipalState();
}

class _PantallaIptvPrincipalState extends State<PantallaIptvPrincipal> {
  final TextEditingController _urlController = TextEditingController();
  final FocusNode _urlFocusNode = FocusNode();
  final FocusNode _cargarFocusNode = FocusNode();
  final FocusNode _anteriorFocusNode = FocusNode();
  final FocusNode _siguienteFocusNode = FocusNode();
  final FocusNode _pantallaCompletaFocusNode = FocusNode();

  static const String _urlEpg = 'https://raw.githubusercontent.com/davidmuma/EPG_dobleM/master/guiatv.xml';
  List<CanalIptv> _canales = [];
  final Map<String, List<EpgPrograma>> _epgPorCanal = {};
  final Map<String, String> _epgIdPorNombre = {};
  final Set<String> _idsEpgDisponibles = {};
  bool _cargandoEpg = false;
  bool _mostrarGuia = false;
  int _indiceActual = -1;
  bool _cargandoLista = false;
  String? _mensajeError;
  bool _pantallaCompleta = false;
  bool _cargandoVideo = false;
  VideoPlayerController? _videoController;

  @override
  void initState() {
    super.initState();
    _cargarUrlGuardada();
  }

  Future<void> _cargarUrlGuardada() async {
    final preferencias = await SharedPreferences.getInstance();
    final urlGuardada = preferencias.getString('url_m3u_guardada');
    if (!mounted || urlGuardada == null || urlGuardada.isEmpty) return;
    _urlController.text = urlGuardada;
  }

  @override
  void dispose() {
    _videoController?.dispose();
    _urlController.dispose();
    _urlFocusNode.dispose();
    _cargarFocusNode.dispose();
    _anteriorFocusNode.dispose();
    _siguienteFocusNode.dispose();
    _pantallaCompletaFocusNode.dispose();
    super.dispose();
  }

  Future<void> _cargarListaM3u() async {
    final textoUrl = _urlController.text.trim();
    final uri = Uri.tryParse(textoUrl);

    if (uri == null || !(uri.scheme == 'http' || uri.scheme == 'https') || uri.host.isEmpty) {
      setState(() {
        _mensajeError = 'Introduce una URL válida que empiece por http:// o https://';
      });
      return;
    }

    final preferencias = await SharedPreferences.getInstance();
    await preferencias.setString('url_m3u_guardada', textoUrl);

    setState(() {
      _cargandoLista = true;
      _mensajeError = null;
    });

    final client = http.Client();
    try {
      final request = http.Request('GET', uri)
        ..followRedirects = true
        ..maxRedirects = 5
        ..headers['User-Agent'] = 'Mozilla/5.0';

      final streamedResponse = await client.send(request).timeout(
        const Duration(seconds: 20),
      );
      final response = await http.Response.fromStream(streamedResponse);

      if (response.statusCode >= 200 && response.statusCode < 300) {
        final canalesParseados = _parsearM3u(response.body);
        if (canalesParseados.isEmpty) {
          setState(() {
            _canales = [];
            _indiceActual = -1;
            _mensajeError = 'La respuesta se descargó, pero no se encontraron canales válidos en el M3U.';
          });
        } else {
          setState(() {
            _canales = canalesParseados;
            _indiceActual = 0;
            _mensajeError = null;
          });
          await _cargarEpg();
          await _reproducirCanal(0);
        }
      } else {
        setState(() {
          _mensajeError = 'Error al obtener la lista: código HTTP ${response.statusCode}';
        });
      }
    } on TimeoutException {
      setState(() {
        _mensajeError = 'Tiempo de espera agotado al conectar con el servidor.';
      });
    } catch (e) {
      setState(() {
        _mensajeError = 'Error al obtener la lista: $e';
      });
    } finally {
      client.close();
      if (mounted) {
        setState(() {
          _cargandoLista = false;
        });
      }
    }
  }

  List<CanalIptv> _parsearM3u(String contenido) {
    final lineas = contenido.split(RegExp(r'\r?\n'));
    final List<CanalIptv> resultado = [];
    String? nombrePendiente;
    String? grupoPendiente;
    String? epgIdPendiente;
    String? epgNombrePendiente;

    for (final rawLine in lineas) {
      final linea = rawLine.trim();
      if (linea.isEmpty) continue;

      if (linea.startsWith('#EXTINF:')) {
        final grupoMatch = RegExp(r'group-title="([^"]*)"').firstMatch(linea);
        grupoPendiente = grupoMatch?.group(1);
        epgIdPendiente = RegExp(r'tvg-id="([^"]*)"').firstMatch(linea)?.group(1);
        epgNombrePendiente = RegExp(r'tvg-name="([^"]*)"').firstMatch(linea)?.group(1);

        final comaIndex = linea.lastIndexOf(',');
        nombrePendiente = comaIndex != -1
            ? linea.substring(comaIndex + 1).trim()
            : 'Canal ${resultado.length + 1}';
        if (nombrePendiente.isEmpty) {
          nombrePendiente = 'Canal ${resultado.length + 1}';
        }
      } else if (!linea.startsWith('#')) {
        final uri = Uri.tryParse(linea);
        if (uri != null && (uri.scheme == 'http' || uri.scheme == 'https')) {
          resultado.add(
            CanalIptv(
              nombre: nombrePendiente ?? 'Canal ${resultado.length + 1}',
              url: linea,
              grupo: grupoPendiente,
              epgId: epgIdPendiente,
              epgNombre: (epgNombrePendiente?.isNotEmpty == true) ? epgNombrePendiente : nombrePendiente,
            ),
          );
        }
        nombrePendiente = null;
        grupoPendiente = null;
        epgIdPendiente = null;
        epgNombrePendiente = null;
      }
    }

    return resultado;
  }

  String _decodificarXml(String valor) => valor
      .replaceAll('&amp;', '&')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&apos;', "'")
      .replaceAll('&#39;', "'");

  String _normalizarNombre(String valor) => valor
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9áéíóúüñ]+'), ' ')
      .trim();

  DateTime? _fechaXmltv(String valor) {
    final match = RegExp(r'^(\d{4})(\d{2})(\d{2})(\d{2})(\d{2})(\d{2})').firstMatch(valor.trim());
    if (match == null) return null;
    try {
      final utc = DateTime.utc(
        int.parse(match.group(1)!), int.parse(match.group(2)!), int.parse(match.group(3)!),
        int.parse(match.group(4)!), int.parse(match.group(5)!), int.parse(match.group(6)!),
      );
      final zona = RegExp(r'([+-])(\d{2})(\d{2})').firstMatch(valor.trim());
      if (zona == null) return utc.toLocal();
      final minutos = (int.parse(zona.group(2)!) * 60 + int.parse(zona.group(3)!)) * (zona.group(1) == '+' ? 1 : -1);
      return utc.subtract(Duration(minutes: minutos)).toLocal();
    } catch (_) { return null; }
  }

  Future<void> _cargarEpg() async {
    if (_canales.isEmpty) return;
    if (mounted) setState(() => _cargandoEpg = true);
    try {
      final response = await http.get(Uri.parse(_urlEpg), headers: {'User-Agent': 'Mozilla/5.0'}).timeout(const Duration(seconds: 35));
      if (response.statusCode < 200 || response.statusCode >= 300) throw Exception('HTTP ${response.statusCode}');
      final xml = response.body;
      final nombresXml = <String, String>{};
      for (final m in RegExp(r'<channel\b([^>]*)>([\s\S]*?)</channel>', caseSensitive: false).allMatches(xml)) {
        final id = RegExp(r'\bid="([^"]+)"').firstMatch(m.group(1)!)?.group(1);
        final nombre = RegExp(r'<display-name[^>]*>([\s\S]*?)</display-name>', caseSensitive: false).firstMatch(m.group(2)!)?.group(1);
        if (id != null && nombre != null) nombresXml[id] = _decodificarXml(nombre.replaceAll(RegExp(r'<[^>]+>'), '').trim());
      }
      final idsPorNombre = <String, String>{};
      for (final entry in nombresXml.entries) { idsPorNombre[_normalizarNombre(entry.value)] = entry.key; }
      if (mounted) {
        setState(() {
          _epgIdPorNombre..clear()..addAll(idsPorNombre);
          _idsEpgDisponibles..clear()..addAll(nombresXml.keys);
        });
      }
      final idsCanal = <int, String>{};
      for (var i = 0; i < _canales.length; i++) {
        final c = _canales[i];
        final id = (c.epgId ?? '').trim();
        if (id.isNotEmpty && nombresXml.containsKey(id)) {
          idsCanal[i] = id;
          continue;
        }
        final nombre = _normalizarNombre(c.epgNombre ?? c.nombre);
        if (idsPorNombre.containsKey(nombre)) {
          idsCanal[i] = idsPorNombre[nombre]!;
        }
      }
      final nuevos = <String, List<EpgPrograma>>{};
      for (final m in RegExp(r'<programme\b([^>]*)>([\s\S]*?)</programme>', caseSensitive: false).allMatches(xml)) {
        final attrs = m.group(1)!;
        final id = RegExp(r'\bchannel="([^"]+)"').firstMatch(attrs)?.group(1);
        if (id == null || !idsCanal.values.contains(id)) continue;
        final inicioRaw = RegExp(r'\bstart="([^"]+)"').firstMatch(attrs)?.group(1);
        final finRaw = RegExp(r'\bstop="([^"]+)"').firstMatch(attrs)?.group(1);
        final inicio = inicioRaw == null ? null : _fechaXmltv(inicioRaw);
        final fin = finRaw == null ? null : _fechaXmltv(finRaw);
        if (inicio == null || fin == null) continue;
        final body = m.group(2)!;
        final tituloRaw = RegExp(r'<title[^>]*>([\s\S]*?)</title>', caseSensitive: false).firstMatch(body)?.group(1);
        if (tituloRaw == null) continue;
        final titulo = _decodificarXml(tituloRaw.replaceAll(RegExp(r'<[^>]+>'), '').trim());
        final descRaw = RegExp(r'<desc[^>]*>([\s\S]*?)</desc>', caseSensitive: false).firstMatch(body)?.group(1);
        final desc = descRaw == null ? null : _decodificarXml(descRaw.replaceAll(RegExp(r'<[^>]+>'), '').trim());
        (nuevos[id] ??= []).add(EpgPrograma(inicio: inicio, fin: fin, titulo: titulo, descripcion: desc));
      }
      for (final lista in nuevos.values) { lista.sort((a, b) => a.inicio.compareTo(b.inicio)); }
      if (mounted) {
        setState(() {
          _epgPorCanal
            ..clear()
            ..addAll(nuevos);
        });
      }
    } catch (e) {
      // La reproducción continúa aunque la guía no esté disponible.
    } finally {
      if (mounted) setState(() => _cargandoEpg = false);
    }
  }

  String _resolverIdEpg(CanalIptv canal) {
    final id = (canal.epgId ?? '').trim();
    if (id.isNotEmpty && _idsEpgDisponibles.contains(id)) return id;
    return _epgIdPorNombre[_normalizarNombre(canal.epgNombre ?? canal.nombre)] ?? '';
  }

  EpgPrograma? _programaActual(CanalIptv canal) {
    final id = _resolverIdEpg(canal);
    final ahora = DateTime.now();
    for (final p in _epgPorCanal[id] ?? const <EpgPrograma>[]) { if (!ahora.isBefore(p.inicio) && ahora.isBefore(p.fin)) return p; }
    return null;
  }

  EpgPrograma? _programaSiguiente(CanalIptv canal) {
    final id = _resolverIdEpg(canal);
    final ahora = DateTime.now();
    for (final p in _epgPorCanal[id] ?? const <EpgPrograma>[]) { if (p.inicio.isAfter(ahora)) return p; }
    return null;
  }

  String _hora(DateTime fecha) => '${fecha.hour.toString().padLeft(2, '0')}:${fecha.minute.toString().padLeft(2, '0')}';

  Widget _construirGuiaFlotante() {
    final ancho = MediaQuery.of(context).size.width;
    return Positioned(
      left: 12, top: 12, bottom: 12,
      width: (ancho * 0.42).clamp(280.0, 440.0).toDouble(),
      child: Material(
        color: const Color(0xF20D1117),
        borderRadius: BorderRadius.circular(14),
        child: Container(
          decoration: BoxDecoration(borderRadius: BorderRadius.circular(14), border: Border.all(color: const Color(0xFF30363D))),
          child: Column(children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 8, 10),
              child: Row(children: [
                const Icon(Icons.live_tv, color: Color(0xFF58A6FF)),
                const SizedBox(width: 8),
                const Expanded(child: Text('GUÍA DE CANALES', style: TextStyle(fontWeight: FontWeight.bold, letterSpacing: 0.8))),
                IconButton(tooltip: 'Cerrar guía', onPressed: () => setState(() => _mostrarGuia = false), icon: const Icon(Icons.close)),
              ]),
            ),
            const Divider(height: 1, color: Color(0xFF30363D)),
            Expanded(child: _canales.isEmpty
              ? const Center(child: Text('Carga una lista IPTV para ver los canales.'))
              : ListView.builder(itemCount: _canales.length, itemBuilder: (context, index) {
                  final canal = _canales[index];
                  final actual = _programaActual(canal);
                  final siguiente = _programaSiguiente(canal);
                  final activo = index == _indiceActual;
                  return InkWell(
                    onTap: () { setState(() => _mostrarGuia = false); _reproducirCanal(index); },
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                      decoration: BoxDecoration(color: activo ? const Color(0x332F81F7) : Colors.transparent, border: const Border(bottom: BorderSide(color: Color(0x2230363D)))),
                      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        SizedBox(width: 30, child: Text('${index + 1}', style: TextStyle(color: activo ? const Color(0xFF58A6FF) : Colors.white54, fontWeight: FontWeight.bold))),
                        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text(canal.nombre, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: FontWeight.w700, color: activo ? const Color(0xFF79C0FF) : Colors.white)),
                          const SizedBox(height: 4),
                          if (actual != null) Text('AHORA · ${_hora(actual.inicio)}  ${actual.titulo}', maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11, color: Color(0xFF3FB950)))
                          else Text(_cargandoEpg ? 'Cargando programación…' : (canal.grupo ?? 'Programación no disponible'), maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11, color: Colors.white54)),
                          if (siguiente != null) Padding(padding: const EdgeInsets.only(top: 3), child: Text('DESPUÉS · ${_hora(siguiente.inicio)}  ${siguiente.titulo}', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 10, color: Colors.white60))),
                        ])),
                        if (activo) const Padding(padding: EdgeInsets.only(left: 6, top: 2), child: Icon(Icons.equalizer, size: 17, color: Color(0xFF3FB950))),
                      ]),
                    ),
                  );
                })),
          ]),
        ),
      ),
    );
  }

  Future<void> _reproducirCanal(int indice) async {
    if (indice < 0 || indice >= _canales.length) return;

    final canal = _canales[indice];
    final uri = Uri.tryParse(canal.url);
    if (uri == null) return;

    setState(() {
      _indiceActual = indice;
      _cargandoVideo = true;
      _mensajeError = null;
    });

    final antiguoController = _videoController;
    _videoController = null;
    await antiguoController?.dispose();

    final nuevoController = VideoPlayerController.networkUrl(uri);
    try {
      await nuevoController.initialize();
      await nuevoController.setLooping(true);
      await nuevoController.play();

      if (!mounted) {
        await nuevoController.dispose();
        return;
      }

      setState(() {
        _videoController = nuevoController;
        _cargandoVideo = false;
      });
    } catch (e) {
      await nuevoController.dispose();
      if (!mounted) return;
      setState(() {
        _videoController = null;
        _cargandoVideo = false;
        _mensajeError = 'No se pudo reproducir "${canal.nombre}": $e';
      });
    }
  }

  void _canalAnterior() {
    if (_canales.isEmpty) return;
    final anterior = (_indiceActual - 1 + _canales.length) % _canales.length;
    _reproducirCanal(anterior);
  }

  void _canalSiguiente() {
    if (_canales.isEmpty) return;
    final siguiente = (_indiceActual + 1) % _canales.length;
    _reproducirCanal(siguiente);
  }

  Future<void> _alternarPantallaCompleta() async {
    final siguienteEstado = !_pantallaCompleta;
    setState(() {
      _pantallaCompleta = siguienteEstado;
    });

    if (siguienteEstado) {
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
      await SystemChrome.setPreferredOrientations([
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
    } else {
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      await SystemChrome.setPreferredOrientations([
        DeviceOrientation.portraitUp,
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
    }
  }

  KeyEventResult _manejarTeclaTv(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;

    if (event.logicalKey == LogicalKeyboardKey.channelUp ||
        event.logicalKey == LogicalKeyboardKey.mediaTrackNext) {
      _canalSiguiente();
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.channelDown ||
        event.logicalKey == LogicalKeyboardKey.mediaTrackPrevious) {
      _canalAnterior();
      return KeyEventResult.handled;
    }
    if (_pantallaCompleta && event.logicalKey == LogicalKeyboardKey.escape) {
      _alternarPantallaCompleta();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final controller = _videoController;
    final tieneVideoListo = controller != null && controller.value.isInitialized;

    return FocusTraversalGroup(
      policy: ReadingOrderTraversalPolicy(),
      child: Focus(
        autofocus: false,
        onKeyEvent: _manejarTeclaTv,
        child: Scaffold(
        body: SafeArea(
          top: !_pantallaCompleta,
          bottom: !_pantallaCompleta,
          left: !_pantallaCompleta,
          right: !_pantallaCompleta,
          child: _pantallaCompleta
              ? _construirVistaPantallaCompleta(tieneVideoListo, controller)
              : _construirVistaNormal(tieneVideoListo, controller),
        ),
        ),
      ),
    );
  }

  Widget _construirVistaPantallaCompleta(
    bool tieneVideoListo,
    VideoPlayerController? controller,
  ) {
    final playerController = controller;
    final listo = tieneVideoListo && playerController != null;

    return GestureDetector(
      onTap: _alternarPantallaCompleta,
      child: Container(
        color: Colors.black,
        child: Stack(
          alignment: Alignment.center,
          children: [
            if (listo)
              Center(
                child: AspectRatio(
                  aspectRatio: playerController.value.aspectRatio > 0
                      ? playerController.value.aspectRatio
                      : 16 / 9,
                  child: VideoPlayer(playerController),
                ),
              ),
            if (_cargandoVideo || !listo)
              const CircularProgressIndicator(),
            Positioned(
              top: 16,
              left: 16,
              child: _BotonTvFocusable(label: _mostrarGuia ? 'Ocultar guía' : 'Guía', icono: Icons.list_alt, onPressed: () => setState(() => _mostrarGuia = !_mostrarGuia)),
            ),
            if (_mostrarGuia) _construirGuiaFlotante(),
            Positioned(
              top: 16,
              right: 16,
              child: _BotonTvFocusable(
                label: 'Salir',
                icono: Icons.fullscreen_exit,
                onPressed: _alternarPantallaCompleta,
              ),
            ),
            if (_indiceActual >= 0 && _indiceActual < _canales.length)
              Positioned(
                bottom: 16,
                left: 16,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.65),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    '${_indiceActual + 1}/${_canales.length} · ${_canales[_indiceActual].nombre}',
                    style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _construirVistaNormal(
    bool tieneVideoListo,
    VideoPlayerController? controller,
  ) {
    final playerController = controller;
    final listo = tieneVideoListo && playerController != null;

    return Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _urlController,
                  focusNode: _urlFocusNode,
                  autofocus: true,
                  keyboardType: TextInputType.url,
                  textInputAction: TextInputAction.go,
                  onSubmitted: (_) => _cargarListaM3u(),
                  decoration: InputDecoration(
                    labelText: 'URL M3U en servidor Tailscale',
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                    filled: true,
                    fillColor: const Color(0xFF161B22),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              _BotonTvFocusable(
                focusNode: _cargarFocusNode,
                label: _cargandoLista ? 'Cargando...' : 'Cargar',
                onPressed: _cargandoLista ? null : _cargarListaM3u,
                destacado: true,
              ),
            ],
          ),
          if (_mensajeError != null) ...[
            const SizedBox(height: 8),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: const Color(0xFF3D1418),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: const Color(0xFFF85149)),
              ),
              child: Text(
                _mensajeError!,
                style: const TextStyle(color: Color(0xFFFFB4AB), fontSize: 13),
              ),
            ),
          ],
          const SizedBox(height: 10),
          AspectRatio(
            aspectRatio: 16 / 9,
            child: Container(
              decoration: BoxDecoration(
                color: Colors.black,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: const Color(0xFF30363D)),
              ),
              clipBehavior: Clip.antiAlias,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  if (listo)
                    Center(
                      child: AspectRatio(
                        aspectRatio: playerController.value.aspectRatio > 0
                            ? playerController.value.aspectRatio
                            : 16 / 9,
                        child: VideoPlayer(playerController),
                      ),
                    ),
                  if (_cargandoVideo)
                    const CircularProgressIndicator()
                  else if (!tieneVideoListo)
                    const Text(
                      'Sin reproducción activa',
                      style: TextStyle(color: Colors.white54),
                    ),
                  Positioned(top: 8, left: 8, child: _BotonTvFocusable(label: _mostrarGuia ? 'Ocultar guía' : 'Guía', icono: Icons.list_alt, onPressed: () => setState(() => _mostrarGuia = !_mostrarGuia))),
                  if (_mostrarGuia) _construirGuiaFlotante(),
                ],
              ),
            ),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            alignment: WrapAlignment.center,
            children: [
              _BotonTvFocusable(
                focusNode: _anteriorFocusNode,
                label: 'Anterior',
                icono: Icons.skip_previous,
                onPressed: _canales.isEmpty ? null : _canalAnterior,
              ),
              _BotonTvFocusable(
                focusNode: _siguienteFocusNode,
                label: 'Siguiente',
                icono: Icons.skip_next,
                onPressed: _canales.isEmpty ? null : _canalSiguiente,
              ),
              _BotonTvFocusable(
                focusNode: _pantallaCompletaFocusNode,
                label: 'Pantalla completa',
                icono: Icons.fullscreen,
                onPressed: _alternarPantallaCompleta,
              ),
            ],
          ),
          const SizedBox(height: 10),
          Expanded(
            child: _canales.isEmpty
                ? const Center(
                    child: Text(
                      'Pulsa Cargar para obtener los canales de la lista M3U.',
                      style: TextStyle(color: Colors.white60),
                    ),
                  )
                : ListView.builder(
                    itemCount: _canales.length,
                    itemBuilder: (context, index) {
                      final canal = _canales[index];
                      final seleccionado = index == _indiceActual;
                      return _TarjetaCanalTv(
                        canal: canal,
                        seleccionado: seleccionado,
                        onSelect: () => _reproducirCanal(index),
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
  final FocusNode? focusNode;
  final String label;
  final IconData? icono;
  final VoidCallback? onPressed;
  final bool destacado;

  const _BotonTvFocusable({
    this.focusNode,
    required this.label,
    this.icono,
    required this.onPressed,
    this.destacado = false,
  });

  @override
  State<_BotonTvFocusable> createState() => _BotonTvFocusableState();
}

class _BotonTvFocusableState extends State<_BotonTvFocusable> {
  bool _tieneFoco = false;

  @override
  Widget build(BuildContext context) {
    final habilitado = widget.onPressed != null;
    final fondo = _tieneFoco
        ? const Color(0xFF1F6FEB)
        : widget.destacado
            ? const Color(0xFF238636)
            : const Color(0xFF21262D);

    return Focus(
      focusNode: widget.focusNode,
      canRequestFocus: habilitado,
      skipTraversal: !habilitado,
      onFocusChange: (focused) {
        if (mounted) {
          setState(() => _tieneFoco = focused);
        }
      },
      onKeyEvent: (node, event) {
        if (!habilitado || event is! KeyDownEvent) return KeyEventResult.ignored;
        if (event.logicalKey == LogicalKeyboardKey.select ||
            event.logicalKey == LogicalKeyboardKey.enter ||
            event.logicalKey == LogicalKeyboardKey.numpadEnter) {
          widget.onPressed?.call();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        decoration: BoxDecoration(
          color: habilitado ? fondo : fondo.withValues(alpha: 0.45),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: _tieneFoco ? Colors.white : const Color(0xFF30363D),
            width: _tieneFoco ? 2 : 1,
          ),
        ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: widget.onPressed,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (widget.icono != null) ...[
                    Icon(widget.icono, size: 18, color: Colors.white),
                    const SizedBox(width: 6),
                  ],
                  Text(
                    widget.label,
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _TarjetaCanalTv extends StatefulWidget {
  final CanalIptv canal;
  final bool seleccionado;
  final VoidCallback onSelect;

  const _TarjetaCanalTv({
    required this.canal,
    required this.seleccionado,
    required this.onSelect,
  });

  @override
  State<_TarjetaCanalTv> createState() => _TarjetaCanalTvState();
}

class _TarjetaCanalTvState extends State<_TarjetaCanalTv> {
  bool _tieneFoco = false;

  @override
  Widget build(BuildContext context) {
    final colorFondo = _tieneFoco
        ? const Color(0xFF1F6FEB).withValues(alpha: 0.35)
        : widget.seleccionado
            ? const Color(0xFF238636).withValues(alpha: 0.25)
            : const Color(0xFF161B22);

    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Focus(
        canRequestFocus: true,
        onFocusChange: (focused) {
          if (mounted) {
            setState(() => _tieneFoco = focused);
          }
        },
        onKeyEvent: (node, event) {
          if (event is! KeyDownEvent) return KeyEventResult.ignored;
          if (event.logicalKey == LogicalKeyboardKey.select ||
              event.logicalKey == LogicalKeyboardKey.enter ||
              event.logicalKey == LogicalKeyboardKey.numpadEnter) {
            widget.onSelect();
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          decoration: BoxDecoration(
            color: colorFondo,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: _tieneFoco
                  ? Colors.white
                  : widget.seleccionado
                      ? const Color(0xFF3FB950)
                      : const Color(0xFF30363D),
              width: _tieneFoco ? 2 : 1,
            ),
          ),
          child: ListTile(
            onTap: widget.onSelect,
            title: Text(
              widget.canal.nombre,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            subtitle: widget.canal.grupo != null && widget.canal.grupo!.isNotEmpty
                ? Text(
                    widget.canal.grupo!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12, color: Colors.white60),
                  )
                : null,
            trailing: Icon(
              widget.seleccionado ? Icons.play_circle_filled : Icons.play_arrow,
              color: widget.seleccionado ? const Color(0xFF3FB950) : Colors.white70,
            ),
          ),
        ),
      ),
    );
  }
}