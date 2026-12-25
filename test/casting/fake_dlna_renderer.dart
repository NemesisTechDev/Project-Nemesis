// PHASE 5: a UPnP/DLNA MediaRenderer imitating an AirScreen-style receiver,
// for DlnaTransport tests that need no TV. It serves a device description,
// the AVTransport / RenderingControl descriptions (SCPD) and the SOAP
// controls, and keeps a tiny playback state machine whose timing and
// faults are set by the test (late Pause confirmation, a Seek that is
// refused or ignored, no RelTime, a stop from the "remote", ...).
import 'dart:async';
import 'dart:convert';
import 'dart:io';

class FakeDlnaRenderer {
  FakeDlnaRenderer({this.friendlyName = 'AirScreen Test'});

  final String friendlyName;

  // ── behaviour the test sets ───────────────────────────────────────────
  /// Time between SetAVTransportURI + Play and PLAYING.
  Duration startDelay = const Duration(milliseconds: 500);

  /// Time between Play/Pause and the state it should lead to.
  Duration confirmDelay = const Duration(milliseconds: 300);

  /// false = Pause is accepted (HTTP 200) but never takes effect.
  bool obeyPause = true;

  /// false = Seek is accepted but the position does not move.
  bool seekWorks = true;

  /// Seek units answered with UPnP fault 710.
  Set<String> refuseSeekUnits = {};

  /// Whether the description lists the Seek action.
  bool declareSeek = true;

  /// false = GetPositionInfo answers NOT_IMPLEMENTED for RelTime and
  /// TrackDuration.
  bool reportPosition = true;

  /// Length of the "file"; reaching it ends playback (STOPPED).
  Duration duration = const Duration(minutes: 2);

  // ── what the test can read ────────────────────────────────────────────
  String state = 'NO_MEDIA_PRESENT';
  String uri = '';
  String lastMetadata = '';
  int pauseCalls = 0;
  int playCalls = 0;
  int setUriCalls = 0;
  final List<String> seekUnits = [];
  final List<String> actions = [];

  Duration _pos = Duration.zero;
  DateTime _tick = DateTime.now();
  int _epoch = 0;
  late HttpServer _server;

  Uri get descriptionUri =>
      Uri.parse('http://127.0.0.1:${_server.port}/desc.xml');
  String get mediaUrl => 'http://127.0.0.1:${_server.port}/media/song.mp3';

  Duration get position {
    _advance();
    return _pos;
  }

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server.listen(_handle);
  }

  Future<void> close() => _server.close(force: true);

  /// The TV's own remote pressed Stop.
  void remoteStop() {
    _advance();
    _epoch++;
    state = 'STOPPED';
  }

  // ── state machine ─────────────────────────────────────────────────────
  void _advance() {
    final now = DateTime.now();
    if (state == 'PLAYING') {
      _pos += now.difference(_tick);
      if (_pos >= duration) {
        _pos = duration;
        state = 'STOPPED'; // natural end
      }
    }
    _tick = now;
  }

  void _later(Duration d, void Function() f) {
    final epoch = _epoch;
    Future<void>.delayed(d, () {
      if (epoch != _epoch) return;
      _advance();
      f();
    });
  }

  String _fmt(Duration d) {
    final s = d.inSeconds;
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(s ~/ 3600)}:${two((s % 3600) ~/ 60)}:${two(s % 60)}';
  }

  Duration _parse(String v) {
    final p = v.split(':').map((e) => int.tryParse(e) ?? 0).toList();
    if (p.length != 3) return Duration.zero;
    return Duration(hours: p[0], minutes: p[1], seconds: p[2]);
  }

  String? _arg(String body, String name) {
    final m = RegExp('<$name>([\\s\\S]*?)</$name>').firstMatch(body);
    return m?.group(1);
  }

  // ── HTTP ──────────────────────────────────────────────────────────────
  Future<void> _handle(HttpRequest req) async {
    final path = req.uri.path;
    try {
      if (path == '/desc.xml') return _xml(req, _description());
      if (path == '/av/scpd.xml') return _xml(req, _avScpd());
      if (path == '/rc/scpd.xml') return _xml(req, _rcScpd());
      if (path.startsWith('/media/')) {
        req.response
          ..statusCode = 200
          ..headers.contentType = ContentType('audio', 'mpeg')
          ..add(List<int>.filled(2048, 0));
        await req.response.close();
        return;
      }
      if (path == '/av/control' || path == '/rc/control') {
        final body = await utf8.decoder.bind(req).join();
        final header = req.headers.value('SOAPAction') ?? '';
        final action = header.replaceAll('"', '').split('#').last;
        return _soap(req, path == '/av/control', action, body);
      }
      req.response.statusCode = 404;
      await req.response.close();
    } catch (_) {
      try {
        await req.response.close();
      } catch (_) {}
    }
  }

  Future<void> _xml(HttpRequest req, String xml) async {
    req.response
      ..statusCode = 200
      ..headers.contentType = ContentType('text', 'xml', charset: 'utf-8')
      ..write(xml);
    await req.response.close();
  }

  Future<void> _fault(HttpRequest req, int code) async {
    req.response
      ..statusCode = 500
      ..headers.contentType = ContentType('text', 'xml', charset: 'utf-8')
      ..write('<?xml version="1.0"?><s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/"><s:Body><s:Fault><faultcode>s:Client</faultcode><faultstring>UPnPError</faultstring><detail><UPnPError xmlns="urn:schemas-upnp-org:control-1-0"><errorCode>$code</errorCode><errorDescription>fault</errorDescription></UPnPError></detail></s:Fault></s:Body></s:Envelope>');
    await req.response.close();
  }

  Future<void> _soap(
      HttpRequest req, bool av, String action, String body) async {
    final service = av
        ? 'urn:schemas-upnp-org:service:AVTransport:1'
        : 'urn:schemas-upnp-org:service:RenderingControl:1';
    String reply(String inner) =>
        '<?xml version="1.0"?><s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/"><s:Body><u:${action}Response xmlns:u="$service">$inner</u:${action}Response></s:Body></s:Envelope>';

    if (!av) {
      if (action == 'GetVolume') {
        return _xml(req, reply('<CurrentVolume>20</CurrentVolume>'));
      }
      return _xml(req, reply(''));
    }

    actions.add(action);
    _advance();
    switch (action) {
      case 'GetTransportInfo':
        return _xml(
            req,
            reply('<CurrentTransportState>$state</CurrentTransportState>'
                '<CurrentTransportStatus>OK</CurrentTransportStatus>'
                '<CurrentSpeed>1</CurrentSpeed>'));
      case 'GetPositionInfo':
        final rel = reportPosition ? _fmt(_pos) : 'NOT_IMPLEMENTED';
        final dur = reportPosition ? _fmt(duration) : 'NOT_IMPLEMENTED';
        return _xml(
            req,
            reply('<Track>1</Track><TrackDuration>$dur</TrackDuration>'
                '<TrackURI>$uri</TrackURI><RelTime>$rel</RelTime>'
                '<AbsTime>$rel</AbsTime>'));
      case 'GetCurrentTransportActions':
        return _xml(
            req, reply('<Actions>Play,Pause,Stop${declareSeek ? ',Seek' : ''}</Actions>'));
      case 'SetAVTransportURI':
        setUriCalls++;
        _epoch++;
        uri = (_arg(body, 'CurrentURI') ?? '').replaceAll('&amp;', '&');
        lastMetadata = _arg(body, 'CurrentURIMetaData') ?? '';
        _pos = Duration.zero;
        state = 'STOPPED';
        return _xml(req, reply(''));
      case 'Play':
        playCalls++;
        if (state == 'PAUSED_PLAYBACK') {
          _later(confirmDelay, () => state = 'PLAYING');
        } else if (state == 'STOPPED' && uri.isNotEmpty) {
          state = 'TRANSITIONING';
          _later(startDelay, () => state = 'PLAYING');
        }
        return _xml(req, reply(''));
      case 'Pause':
        pauseCalls++;
        if (state == 'PLAYING' && obeyPause) {
          _later(confirmDelay, () => state = 'PAUSED_PLAYBACK');
        }
        return _xml(req, reply(''));
      case 'Stop':
        _epoch++;
        state = 'STOPPED';
        _pos = Duration.zero;
        return _xml(req, reply(''));
      case 'Seek':
        final unit = _arg(body, 'Unit') ?? '';
        seekUnits.add(unit);
        if (refuseSeekUnits.contains(unit)) return _fault(req, 710);
        if (seekWorks) _pos = _parse(_arg(body, 'Target') ?? '');
        return _xml(req, reply(''));
    }
    return _fault(req, 401);
  }

  String _description() =>
      '<?xml version="1.0"?><root xmlns="urn:schemas-upnp-org:device-1-0"><device>'
      '<deviceType>urn:schemas-upnp-org:device:MediaRenderer:1</deviceType>'
      '<friendlyName>$friendlyName</friendlyName>'
      '<manufacturer>AirScreen</manufacturer><modelName>AirScreen</modelName>'
      '<UDN>uuid:fake-renderer-1</UDN><serviceList>'
      '<service><serviceType>urn:schemas-upnp-org:service:AVTransport:1</serviceType>'
      '<controlURL>/av/control</controlURL><SCPDURL>/av/scpd.xml</SCPDURL></service>'
      '<service><serviceType>urn:schemas-upnp-org:service:RenderingControl:1</serviceType>'
      '<controlURL>/rc/control</controlURL><SCPDURL>/rc/scpd.xml</SCPDURL></service>'
      '</serviceList></device></root>';

  String _avScpd() {
    final names = [
      'SetAVTransportURI',
      'GetTransportInfo',
      'GetPositionInfo',
      'GetCurrentTransportActions',
      'Play',
      'Pause',
      'Stop',
      if (declareSeek) 'Seek',
    ];
    return '<?xml version="1.0"?><scpd><actionList>'
        '${names.map((n) => '<action><name>$n</name></action>').join()}'
        '</actionList><serviceStateTable>'
        '<stateVariable><name>A_ARG_TYPE_SeekMode</name><allowedValueList>'
        '<allowedValue>REL_TIME</allowedValue><allowedValue>ABS_TIME</allowedValue>'
        '</allowedValueList></stateVariable>'
        '<stateVariable><name>TransportPlaySpeed</name><allowedValueList>'
        '<allowedValue>1</allowedValue></allowedValueList></stateVariable>'
        '</serviceStateTable></scpd>';
  }

  String _rcScpd() =>
      '<?xml version="1.0"?><scpd><serviceStateTable><stateVariable><name>Volume</name>'
      '<allowedValueRange><minimum>0</minimum><maximum>100</maximum></allowedValueRange>'
      '</stateVariable></serviceStateTable></scpd>';
}
