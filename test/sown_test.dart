import 'package:field_measure/data/storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';

void main() {
  test('контур посева сохраняется и не считается загонкой', () {
    final f = FieldRecord(
      id: 's1',
      name: 'Поле 1 — посеяно 2026',
      points: [const LatLng(51, 71), const LatLng(51, 71.01), const LatLng(51.01, 71.01)],
      created: DateTime(2026, 5, 1),
      parentId: 'p1',
      role: 'sown',
    );
    final back = FieldRecord.fromJson(f.toJson());
    expect(back.isSown, true);
    expect(back.isStrip, true);
    expect(back.isPlainStrip, false);
    expect(back.parentId, 'p1');
  });

  test('обычная запись без role', () {
    final f = FieldRecord(id: 'a', name: 'А', points: const [], created: DateTime(2026));
    expect(f.toJson().containsKey('role'), false);
    expect(FieldRecord.fromJson(f.toJson()).isSown, false);
  });
}
