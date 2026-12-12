import 'package:field_measure/fort/fort_client.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Fort: разбор дерева объектов', () {
    final data = {
      'result': 'Ok',
      'children': [
        {
          'name': 'Тракторы',
          'isgroup': true,
          'children': [
            {'name': 'МТЗ-82', 'id': 101, 'leaf': true},
            {'name': 'К-700', 'id': 102, 'leaf': true},
          ]
        }
      ]
    };
    final o = parseObjects(data);
    expect(o.map((e) => e.name), ['К-700', 'МТЗ-82']);
  });

  test('Fort: разбор трека и времени', () {
    final data = {
      'coords': [
        {'lat': 51.1, 'lon': 71.4, 'tm': '2026-05-01 06:00:00', 'speed': 12},
        {'lat': 51.11, 'lon': 71.41, 'tm': '2026-05-01 06:01:00', 'speed': 14},
      ]
    };
    final t = parseTrack(data, false);
    expect(t.length, 2);
    expect(t.first.time, DateTime(2026, 5, 1, 6));
    expect(t.last.speed, 14);
    expect(toServer(DateTime(2026, 5, 1, 6, 5, 7), false), '2026-05-01 06:05:07');
    expect(fromServer('01.05.2026 06:00', false), DateTime(2026, 5, 1, 6));
  });

  test('Fort: адрес сервера из ссылки', () {
    expect(fortServer('fort.mbk.company/login/index.html'), 'https://fort.mbk.company');
  });
}
