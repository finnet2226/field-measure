import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_map/flutter_map.dart';

import 'tiles.dart';

/// Bing: тайлы адресуются quadkey.
class BingTileProvider extends DiskTileProvider {
  BingTileProvider() : super('bing_sat');

  static String quadKey(int x, int y, int z) {
    final b = StringBuffer();
    for (var i = z; i > 0; i--) {
      var d = 0;
      final m = 1 << (i - 1);
      if (x & m != 0) d++;
      if (y & m != 0) d += 2;
      b.write(d);
    }
    return b.toString();
  }

  @override
  String getTileUrl(TileCoordinates c, TileLayer options) =>
      'https://ecn.t${(c.x + c.y) % 4}.tiles.virtualearth.net/tiles/a${quadKey(c.x, c.y, c.z)}.jpeg?g=1';
}

// ---------------- Яндекс: эллипсоидальный Меркатор (EPSG:3395) ----------------

const double _e = 0.0818191908426;

double _tileLat(int y, int z) {
  final n = math.pi - 2 * math.pi * y / (1 << z);
  return math.atan(0.5 * (math.exp(n) - math.exp(-n))) * 180 / math.pi;
}

/// Пиксель Y в сетке EPSG:3395 на масштабе z (тайл 256).
double _yandexPixelY(double lat, int z) {
  final phi = lat * math.pi / 180;
  final s = math.sin(phi);
  final y = math.log(math.tan(math.pi / 4 + phi / 2) * math.pow((1 - _e * s) / (1 + _e * s), _e / 2));
  return (0.5 - y / (2 * math.pi)) * 256 * (1 << z);
}

/// Тайлы Яндекса в проекции 3395 пересобираются под сетку 3857 (1–2 исходных тайла на один).
class YandexTileProvider extends DiskTileProvider {
  final String layer; // map, sat, skl
  YandexTileProvider(this.layer) : super('yandex_$layer');

  String _srcUrl(int x, int y, int z) => layer == 'sat'
      ? 'https://core-sat.maps.yandex.net/tiles?l=sat&x=$x&y=$y&z=$z&scale=1&lang=ru_RU'
      : 'https://core-renderer-tiles.maps.yandex.net/tiles?l=$layer&x=$x&y=$y&z=$z&scale=1&lang=ru_RU';

  @override
  String getTileUrl(TileCoordinates c, TileLayer options) => _srcUrl(c.x, c.y, c.z);

  @override
  ImageProvider getImage(TileCoordinates c, TileLayer options) =>
      _YandexImage(this, c.x, c.y, c.z);
}

class _YandexImage extends ImageProvider<_YandexImage> {
  final YandexTileProvider p;
  final int x, y, z;
  const _YandexImage(this.p, this.x, this.y, this.z);

  @override
  Future<_YandexImage> obtainKey(ImageConfiguration configuration) => SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(_YandexImage key, ImageDecoderCallback decode) =>
      MultiFrameImageStreamCompleter(codec: _load(decode), scale: 1.0);

  Future<Uint8List> _src(int ty) async {
    final f = TileCache.file(p.cacheKey, z, x, ty);
    if (await f.exists()) return f.readAsBytes();
    final r = await p.client.get(Uri.parse(p._srcUrl(x, ty, z)), headers: p.headers).timeout(const Duration(seconds: 20));
    if (r.statusCode != 200 || r.bodyBytes.isEmpty) throw HttpException('yandex ${r.statusCode}');
    try {
      await f.parent.create(recursive: true);
      await f.writeAsBytes(r.bodyBytes);
    } catch (_) {}
    return r.bodyBytes;
  }

  Future<ui.Codec> _load(ImageDecoderCallback decode) async {
    final top = _yandexPixelY(_tileLat(y, z), z);
    final bottom = _yandexPixelY(_tileLat(y + 1, z), z);
    final ty0 = (top / 256).floor(), ty1 = ((bottom - 1e-6) / 256).floor();
    final k = 256 / (bottom - top);
    final rec = ui.PictureRecorder();
    final canvas = ui.Canvas(rec, const ui.Rect.fromLTWH(0, 0, 256, 256));
    final paint = ui.Paint()..filterQuality = ui.FilterQuality.medium;
    for (var ty = ty0; ty <= ty1; ty++) {
      final bytes = await _src(ty);
      final codec = await ui.instantiateImageCodec(bytes);
      final img = (await codec.getNextFrame()).image;
      final dstTop = (ty * 256 - top) * k;
      canvas.drawImageRect(
        img,
        ui.Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble()),
        ui.Rect.fromLTWH(0, dstTop, 256, 256 * k),
        paint,
      );
    }
    final out = await rec.endRecording().toImage(256, 256);
    final data = await out.toByteData(format: ui.ImageByteFormat.png);
    final buf = await ui.ImmutableBuffer.fromUint8List(data!.buffer.asUint8List());
    return decode(buf);
  }

  @override
  bool operator ==(Object other) =>
      other is _YandexImage && other.x == x && other.y == y && other.z == z && other.p.layer == p.layer;

  @override
  int get hashCode => Object.hash(x, y, z, p.layer);
}
