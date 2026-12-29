import 'package:esp32_photoframe_app/services/server_schedules.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> _at(String url, {bool manage = true}) => {
  'source': 'url',
  'url': url,
  'manage_config': manage,
};

void main() {
  const nas = 'http://nas:9607/image',
      nasStatus = 'http://nas:9607/api/frame-status';
  const home = 'https://home.example/a/image/immich';
  const homeStatus = 'https://home.example/a/api/frame-status';
  final storage = {'source': 'storage', 'url': nas};

  test('the status update URL is next to the images', () {
    expect(statusUrlFor(nas), nasStatus);
    expect(statusUrlFor(' $home?token=x '), homeStatus);
    expect(statusUrlFor('http://nas/photos'), isNull);
    expect(statusUrlFor('nas/image'), isNull);
    expect(
      statusUrlFor('http://MyNAS.local:80/image'),
      'http://MyNAS.local:80/api/frame-status',
    );
    expect(
      statusUrlFor('http://nas/image/image'),
      'http://nas/image/api/frame-status',
    );
    expect(statusUrlFor('http://${'a' * 240}/image'), isNull);
    expect(statusUrlFor(''), isNull);
  });

  test('it is filled in, moved and cleared with the server', () {
    String? next(
      String? current,
      List<Map<String, dynamic>> before,
      List<Map<String, dynamic>> after,
    ) => newStatusUrl(current, before, after, shown: {nas, home});

    expect(next('', [storage], [_at(nas)]), nasStatus);
    expect(next(null, [storage], [_at(nas)]), isNull, reason: 'old firmware');
    expect(next('', [_at(nas)], [_at(nas)]), isNull, reason: 'cleared');
    expect(next('', [storage], [_at(nas, manage: false)]), isNull);
    expect(next('', [storage], [_at('http://other/image')]), isNull);
    expect(next('http://x/y', [storage], [_at(nas)]), isNull);
    expect(next('http://x/y', [_at(nas)], [storage]), isNull);
    expect(next(nasStatus, [_at(nas)], [_at(nas), storage]), isNull);
    expect(next(nasStatus, [_at(nas)], [storage]), isNull);
    final unmanaged = _at(nas, manage: false);
    const otherUrl = 'http://other/image';
    final other = {..._at(otherUrl, manage: false), 'access_token': 'o'};
    expect(next(nasStatus, [_at(nas)], [other]), '');
    expect(next(nasStatus, [_at(nas)], [_at('$otherUrl?token=o')]), '');
    expect(next(nasStatus, [_at(nas)], [unmanaged, other]), isNull);
    // No PhotoFrame server
    expect(next(nasStatus, [_at(nas)], [_at(otherUrl)]), isNull);
    final photo = {..._at('http://other/photo.jpg'), 'access_token': 'o'};
    expect(next(nasStatus, [_at(nas)], [photo]), isNull);
    // Another's address is its own as long as it is used
    const otherStatus = 'http://other/api/frame-status';
    expect(next(otherStatus, [other], [other, _at(nas)]), isNull);
    expect(next(nasStatus, [_at(nas)], [other, _at(home)]), homeStatus);
    expect(next(nasStatus, [_at(nas)], [_at(nas, manage: false)]), isNull);
    expect(next(nasStatus, [_at(nas)], [_at(home)]), homeStatus);
    expect(next('', [unmanaged], [_at(nas)]), nasStatus);
    expect(next(nasStatus, [unmanaged], [unmanaged]), isNull, reason: 'own');
    expect(next(nasStatus, [unmanaged], [unmanaged, _at(home)]), homeStatus);
    expect(next(nasStatus, [unmanaged], [_at(home)]), homeStatus);
    expect(next(nasStatus, [unmanaged], [other]), '');
    // A server that tells whether it filled it in before
    String? told(bool filled, List<Map<String, dynamic>> before) =>
        newStatusUrl(
          '',
          before,
          [_at(nas), _at(nas)],
          shown: {nas},
          filled: filled,
        );
    expect(told(false, [_at(nas)]), nasStatus, reason: 'new to the setting');
    expect(told(false, [storage]), nasStatus);
    expect(told(true, [_at(nas)]), isNull, reason: 'cleared');
    expect(told(true, [storage]), isNull, reason: 'cleared');
    // Signed out, no image URL is known as the server's
    final token = {..._at(nas, manage: false), 'access_token': 't'};
    expect(newStatusUrl(nasStatus, [_at(nas)], [other]), '');
    expect(newStatusUrl(nasStatus, [_at(nas)], [token]), isNull);
  });
}
