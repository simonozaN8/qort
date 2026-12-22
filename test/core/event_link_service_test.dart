import 'package:flutter_test/flutter_test.dart';
import 'package:sporto_projektas/core/services/event_link_service.dart';

void main() {
  const id = '11906c34-0000-4000-8000-00000000000a';

  test('atpažįsta renginio ir turnyro nuorodas', () {
    expect(EventLinkService.parse(Uri.parse('https://app.qort.lt/event/$id')),
        (kind: EventLinkKind.event, id: id));
    expect(
        EventLinkService.parse(
            Uri.parse('https://app.qort.lt/event/$id/?a=1#/')),
        (kind: EventLinkKind.event, id: id));
    expect(
        EventLinkService.parse(
            Uri.parse('https://app.qort.lt/tournament/$id')),
        (kind: EventLinkKind.tournament, id: id));
  });

  test('kitų adresų neliečia', () {
    for (final u in ['', '/', '/event', '/event/abc', '/kita/$id', '/event/$id/x']) {
      expect(EventLinkService.parse(Uri.parse('https://app.qort.lt$u')), isNull,
          reason: u);
    }
  });
}
