import 'package:esp32_photoframe_app/models/page.dart';
import 'package:esp32_photoframe_app/services/page_markup.dart';
import 'package:esp32_photoframe_app/services/pages.dart';
import 'package:flutter_test/flutter_test.dart';

// The same cases as webapp/src/utils/markup.test.ts of the server
void main() {
  const kit = PageKit(
    layouts: [],
    widgets: [
      PageWidget(
        id: 'core/date',
        name: 'Date',
        sizes: ['card', 'overlay'],
        settings: [
          WidgetSetting(key: 'format', type: 'date_format', label: 'format'),
        ],
      ),
      PageWidget(
        id: 'core/chart',
        name: 'Chart',
        sizes: ['card'],
        settings: [
          WidgetSetting(key: 'title', type: 'text', label: 'title'),
          WidgetSetting(
            key: 'hours',
            type: 'number',
            label: 'hours',
            initial: 24,
          ),
          WidgetSetting(key: 'large', type: 'switch', label: 'large'),
          WidgetSetting(
            key: 'dots',
            type: 'switch',
            label: 'dots',
            initial: true,
          ),
          WidgetSetting(key: 'entity', type: 'ha_entity', label: 'entity'),
        ],
      ),
    ],
  );

  test('finds the nth widget, not those that only look like one', () {
    const html = '''<style>/* <widget> */</style><title><widget></title>
<!-- <placeholder> --><widgets></widgets><widget-slot></widget-slot>
<setting id="a"></setting>
<widget type="a" title="1 > 0"/><p></p><Placeholder
  id="b"></placeholder>''';
    String? text(int n) => switch (tagAt(html, n)) {
      (final from, final to) => html.substring(from, to),
      null => null,
    };
    expect(text(0), '<widget type="a" title="1 > 0"/>');
    expect(text(1), '<Placeholder\n  id="b">');
    expect(text(2), isNull);
    expect(text(-1), isNull);
  });

  test('takes what starts first: a comment, a style or a tag', () {
    const tag = '<widget type="core/date"></widget>';
    for (final html in [
      '<style>/* <!-- */</style>$tag<!-- x -->',
      '<!-- <style> -->$tag<style></style>',
      '<p title="<widget>">$tag</p>',
      '$tag<!-- never ended $tag',
      '<!-->$tag<!-- x -->',
      '<!--->$tag<!-- x -->',
      '<style media=all/>$tag</style>$tag',
      '<title-bar>$tag</title-bar><title>$tag</title>',
    ]) {
      expect(placesIn(html, kit), hasLength(1), reason: html);
    }
    expect(placesIn('<svg><title/></svg>$tag', kit), isEmpty);
  });

  test('reads quotes and letters by name as a browser does', () {
    const html = '''<widget type=core/chart title=O'Brien></widget><p don't>
<widget type="core/chart" title="&deg;C &#x27;a&#39; &amp;deg; <!-- <style>"/>''';
    final items = placesIn(html, kit);
    expect(items.map((i) => i.settings['title']), [
      "O'Brien",
      "°C 'a' &deg; <!-- <style>",
    ]);
    String titled(String title) =>
        withPlace(html, 1, items[1].copyWith(settings: {'title': title}), kit);
    final to = titled('5 > 4 &deg;');
    expect(to, contains('title="5 > 4 &amp;deg;"/>'));
    expect(placesIn(to, kit)[1].settings['title'], '5 > 4 &deg;');
    // One not known here stays what it is
    expect(
      titled('Caf&eacute; & R&D'),
      contains('"Caf&eacute; &amp; R&amp;D"'),
    );
  });

  test('leaves a tag whole when one of its attributes goes', () {
    String without(String html) => withPlace(
      html,
      0,
      placesIn(html, kit)[0].copyWith(widget: '', color: '', settings: {}),
      kit,
    );
    expect(
      without('<placeholder type="core/date"label="A">'),
      '<placeholder label="A">',
    );
    // The last one counts, but all of them go
    expect(
      without(
        '<placeholder type="core/chart" title="a" color="red" title="b" '
        'color="blue">',
      ),
      '<placeholder>',
    );
  });

  test('reads the widgets and placeholders as the server does', () {
    const html =
        '''<widget id="c" type="core/chart" color="#FFEEDD" text-color='red'
  title="Attic &amp; &quot;Hall&quot;" hours=48 large dots="false" scale="1.5"></widget>
<placeholder id="p" label="Left card" form="overlay" type="core/date" format="2006"/>
<placeholder></placeholder><widget type="ada/gone" x="1"></widget>''';
    final [chart, left, empty, gone] = placesIn(html, kit);
    expect(
      (chart.id, chart.zone, chart.widget, chart.open),
      ('c', 'cards', 'core/chart', false),
    );
    expect(
      (chart.color, chart.textColor, chart.scale),
      ('#ffeedd', 'red', 1.5),
    );
    expect(chart.settings, {
      'title': 'Attic & "Hall"',
      'hours': 48,
      'large': true,
      'dots': false,
    });
    expect((left.zone, left.open, left.label), ('overlay', true, 'Left card'));
    expect(left.settings, {'format': '2006'});
    expect((empty.widget, empty.open, empty.scale), ('', true, 1));
    expect(gone.widget, 'ada/gone');
    expect(gone.settings, isEmpty);
  });

  test('changes only what is different in the tag of one', () {
    const html = '''<!-- <widget type="core/chart"> -->
<Widget   TYPE='core/chart' class="a  b"
  title='Attic' data-x=1 ></Widget>
<widget type="core/chart" title="Attic"/>''';
    String change(int n, PageItem Function(PageItem) to, [String of = html]) =>
        withPlace(of, n, to(placesIn(of, kit)[n]), kit);
    expect(change(0, (i) => i), html);
    expect(
      change(0, (i) => i.copyWith(settings: {'title': 'A "B" & C'})),
      html.replaceFirst("title='Attic'", 'title="A &quot;B&quot; &amp; C"'),
    );
    // Gone with the space before it
    expect(
      change(0, (i) => i.copyWith(settings: {})),
      html.replaceFirst("\n  title='Attic'", ''),
    );
    expect(
      change(
        1,
        (i) => i.copyWith(
          color: 'blue',
          accentColor: 'red',
          scale: 2,
          settings: {
            'title': 'Attic',
            'hours': 12,
            'large': true,
            'dots': false,
          },
        ),
      ),
      html.replaceFirst(
        'title="Attic"/>',
        'title="Attic" color="blue" accent-color="red" scale="2" hours="12" '
            'large="true" dots="false"/>',
      ),
    );
    expect(
      change(
        0,
        (i) => i.copyWith(scale: 1, settings: {'large': false}),
        '<widget type="core/chart" scale="2" large="true"/>',
      ),
      '<widget type="core/chart"/>',
    );
    // What is the frame's own can't be in the HTML
    expect(
      change(
        1,
        (i) => i.copyWith(settings: {'title': 'Attic', 'entity': 'a.b'}),
      ),
      html,
    );
    expect(
      withPlace(html, 7, const PageItem(zone: 'cards', widget: 'x'), kit),
      html,
    );
  });

  test('puts a new attribute on a line of its own where the others are', () {
    const html = '<widget\n    id="a"\n    type="core/date"\n  ></widget>';
    expect(
      withPlace(html, 0, placesIn(html, kit)[0].copyWith(color: 'red'), kit),
      '<widget\n    id="a"\n    type="core/date"\n    color="red"\n  ></widget>',
    );
    const bare = '<placeholder></placeholder>';
    expect(
      withPlace(bare, 0, placesIn(bare, kit)[0].copyWith(label: 'Left'), kit),
      '<placeholder label="Left"></placeholder>',
    );
  });

  test('starts a placeholder with another widget, without what the first '
      'had', () {
    const html =
        '<placeholder id="a" type="core/chart" title="Attic" hours="9" '
        'color="red"></placeholder>';
    String to(String widget) => withPlace(
      html,
      0,
      placesIn(html, kit)[0].copyWith(widget: widget, settings: {}),
      kit,
    );
    expect(
      to('core/date'),
      '<placeholder id="a" type="core/date" color="red"></placeholder>',
    );
    expect(to(''), '<placeholder id="a" color="red"></placeholder>');
  });

  test('has the settings of the page, and what frames start with', () {
    const html =
        '''<setting id="look" type="choice" label="Look" hint="Of it" options="Light, Dark ,"></setting>
<setting
  id="large"
  type="switch"
  label="Large"
></setting>
<setting id="half"></setting><setting id="x" type="choice" label="X"></setting>''';
    final [look, large] = settingsIn(html);
    expect((look.key, look.label, look.hint), ('look', 'Look', 'Of it'));
    expect(look.options, ['Light', 'Dark']);
    expect((look.initial, large.initial), ('Light', false));
    expect(withDefaults(html, {'look': 'Light', 'large': false}), html);
    final to = withDefaults(html, {'look': 'Dark', 'large': true});
    expect(to, contains('options="Light, Dark ," default="Dark"></setting>'));
    expect(to, contains('  label="Large"\n  default="true"\n></setting>'));
    expect(settingsIn(to).map((s) => s.initial), ['Dark', true]);

    // The last of several IDs counts
    const b = '<setting id="a" id="b" type="switch" label="B">';
    const a = '<setting id="a" type="switch" label="A"';
    expect(withDefaults('$b$a>', {'a': true}), '$b$a default="true">');
  });

  test('the line that is wrong', () {
    expect(lineIn('Line 12: there is no widget'), 12);
    expect(lineIn('line 3: no'), 3);
    expect(lineIn('The HTML is larger than 64 KB'), 0);
    expect(lineIn('See line 3: no'), 0);
  });
}
