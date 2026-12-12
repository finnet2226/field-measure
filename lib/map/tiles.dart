import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:path_provider/path_provider.dart';

/// НСПД использует сертификат НУЦ Минцифры, которому Android не доверяет.
/// Разрешаем его ТОЛЬКО для доменов nspd.gov.ru.
http.BaseClient buildHttpClient() {
  final io = HttpClient()
    ..connectionTimeout = const Duration(seconds: 15)
    ..maxConnectionsPerHost = 8
    ..badCertificateCallback = (cert, host, port) =>
        host == 'nspd.gov.ru' || host.endsWith('.nspd.gov.ru');
  return IOClient(io);
}

final http.BaseClient sharedClient = buildHttpClient();

/// Дисковый кэш тайлов: <support>/tiles/<слой>/<z>/<x>/<y>.tile
class TileCache {
  static String root = '';

  static Future<void> init() async {
    final d = await getApplicationSupportDirectory();
    root = '${d.path}${Platform.pathSeparator}tiles';
    await Directory(root).create(recursive: true);
  }

  static File file(String layer, int z, int x, int y) {
    final s = Platform.pathSeparator;
    return File('$root$s$layer$s$z$s$x$s$y.tile');
  }

  /// Размер кэша в байтах и число файлов.
  static Future<(int, int)> stats() async {
    var size = 0, n = 0;
    final d = Directory(root);
    if (!await d.exists()) return (0, 0);
    await for (final e in d.list(recursive: true, followLinks: false)) {
      if (e is File) {
        n++;
        size += await e.length();
      }
    }
    return (size, n);
  }

  static Future<void> clear() async {
    final d = Directory(root);
    if (await d.exists()) await d.delete(recursive: true);
    await d.create(recursive: true);
  }
}

/// Картинка тайла: сначала из файла, иначе из сети с сохранением в файл.
class CachedTileImage extends ImageProvider<CachedTileImage> {
  final String url;
  final File file;
  final Map<String, String> headers;
  final http.BaseClient client;

  const CachedTileImage(this.url, this.file, this.headers, this.client);

  @override
  Future<CachedTileImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture<CachedTileImage>(this);

  @override
  ImageStreamCompleter loadImage(CachedTileImage key, ImageDecoderCallback decode) =>
      MultiFrameImageStreamCompleter(codec: _load(decode), scale: 1.0);

  Future<ui.Codec> _load(ImageDecoderCallback decode) async {
    Uint8List bytes;
    if (await file.exists()) {
      bytes = await file.readAsBytes();
    } else {
      final r = await client.get(Uri.parse(url), headers: headers).timeout(const Duration(seconds: 20));
      final ct = r.headers['content-type'] ?? '';
      if (r.statusCode != 200 || r.bodyBytes.isEmpty || ct.contains('xml') || ct.contains('html')) {
        throw HttpException('tile ${r.statusCode}', uri: Uri.parse(url));
      }
      bytes = r.bodyBytes;
      try {
        await file.parent.create(recursive: true);
        await file.writeAsBytes(bytes, flush: false);
      } catch (_) {}
    }
    final buf = await ui.ImmutableBuffer.fromUint8List(bytes);
    return decode(buf);
  }

  @override
  bool operator ==(Object other) => other is CachedTileImage && other.url == url;

  @override
  int get hashCode => url.hashCode;
}

/// Тайл-провайдер с дисковым кэшем. [cacheKey] — имя папки слоя.
class DiskTileProvider extends TileProvider {
  final String cacheKey;
  final http.BaseClient client;

  DiskTileProvider(this.cacheKey, {Map<String, String>? headers, http.BaseClient? client})
      : client = client ?? sharedClient,
        super(headers: headers ?? <String, String>{});

  File fileFor(TileCoordinates c) => TileCache.file(cacheKey, c.z, c.x, c.y);

  @override
  ImageProvider getImage(TileCoordinates coordinates, TileLayer options) =>
      CachedTileImage(getTileUrl(coordinates, options), fileFor(coordinates), headers, client);
}

/// Описание слоя для отображения и для скачивания района.
class LayerSpec {
  final String title;
  final TileLayer layer;
  final DiskTileProvider provider;
  final int maxNativeZoom;
  final bool allowBulk; // можно ли скачивать район (OSM запрещает массовую загрузку)
  LayerSpec(this.title, this.layer, this.provider, this.maxNativeZoom, {this.allowBulk = true});
}

// ---------- расчёт тайлов района ----------

int lonToTileX(double lon, int z) => ((lon + 180) / 360 * (1 << z)).floor().clamp(0, (1 << z) - 1);

int latToTileY(double lat, int z) {
  final r = lat.clamp(-85.05112878, 85.05112878) * math.pi / 180;
  final y = (1 - math.log(math.tan(r) + 1 / math.cos(r)) / math.pi) / 2 * (1 << z);
  return y.floor().clamp(0, (1 << z) - 1);
}

int countTiles(LatLngBounds b, int zMin, int zMax) {
  var n = 0;
  for (var z = zMin; z <= zMax; z++) {
    final x0 = lonToTileX(b.west, z), x1 = lonToTileX(b.east, z);
    final y0 = latToTileY(b.north, z), y1 = latToTileY(b.south, z);
    n += (x1 - x0 + 1) * (y1 - y0 + 1);
  }
  return n;
}

Iterable<TileCoordinates> tilesIn(LatLngBounds b, int zMin, int zMax) sync* {
  for (var z = zMin; z <= zMax; z++) {
    final x0 = lonToTileX(b.west, z), x1 = lonToTileX(b.east, z);
    final y0 = latToTileY(b.north, z), y1 = latToTileY(b.south, z);
    for (var x = x0; x <= x1; x++) {
      for (var y = y0; y <= y1; y++) {
        yield TileCoordinates(x, y, z);
      }
    }
  }
}

class DownloadProgress {
  int done = 0;
  int skipped = 0;
  int failed = 0;
  final int total;
  bool cancelled = false;
  DownloadProgress(this.total);
}

/// Скачивает тайлы района в кэш (6 потоков).
Future<void> downloadRegion(
  List<LayerSpec> specs,
  LatLngBounds bounds,
  int zMin,
  int zMax,
  DownloadProgress p,
  void Function() onTick,
) async {
  final jobs = <(LayerSpec, TileCoordinates)>[];
  for (final s in specs) {
    for (final t in tilesIn(bounds, zMin, math.min(zMax, s.maxNativeZoom))) {
      jobs.add((s, t));
    }
  }
  var idx = 0;
  Future<void> worker() async {
    while (!p.cancelled) {
      if (idx >= jobs.length) return;
      final (s, t) = jobs[idx++];
      final f = s.provider.fileFor(t);
      try {
        if (await f.exists()) {
          p.skipped++;
        } else {
          final url = s.provider.getTileUrl(t, s.layer);
          final r = await s.provider.client
              .get(Uri.parse(url), headers: s.provider.headers)
              .timeout(const Duration(seconds: 25));
          final ct = r.headers['content-type'] ?? '';
          if (r.statusCode == 200 && r.bodyBytes.isNotEmpty && !ct.contains('xml') && !ct.contains('html')) {
            await f.parent.create(recursive: true);
            await f.writeAsBytes(r.bodyBytes);
          } else {
            p.failed++;
          }
        }
      } catch (_) {
        p.failed++;
      }
      p.done++;
      onTick();
    }
  }

  await Future.wait(List.generate(6, (_) => worker()));
}
