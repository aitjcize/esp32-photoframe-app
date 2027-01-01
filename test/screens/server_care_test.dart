import 'dart:async';

import 'package:esp32_photoframe_app/models/bluetooth_wake.dart';
import 'package:esp32_photoframe_app/models/device.dart';
import 'package:esp32_photoframe_app/providers/server_provider.dart';
import 'package:esp32_photoframe_app/screens/account_screen.dart';
import 'package:esp32_photoframe_app/screens/accounts_screen.dart';
import 'package:esp32_photoframe_app/screens/app_settings_screen.dart';
import 'package:esp32_photoframe_app/screens/server_account_screen.dart';
import 'package:esp32_photoframe_app/screens/server_gallery.dart';
import 'package:esp32_photoframe_app/screens/server_screen.dart';
import 'package:esp32_photoframe_app/screens/server_settings_screen.dart';
import 'package:esp32_photoframe_app/screens/server_tokens_screen.dart';
import 'package:esp32_photoframe_app/services/saved_devices.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fake_frame.dart';
import '../support/fake_server.dart';
import '../support/harness.dart';

/// Looking after the server: its accounts, settings, albums and frames.
void main() {
  late FakeServer server;
  late ServerProvider provider;
  late List<String> browsed;

  setUp(() {
    resetStorage();
    server = FakeServer();
    browsed = [];
    // The browser is asked over a channel where there is no platform
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/url_launcher'),
          (call) async {
            if (call.method == 'launch') {
              browsed.add((call.arguments as Map)['url'] as String);
            }
            return true;
          },
        );
  });

  Future<void> open(
    WidgetTester tester,
    Widget screen, {
    bool connect = true,
  }) async {
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    provider = ServerProvider(client: server.client, now: () => server.now);
    if (connect) await provider.connect('nas.local', 'admin', 'pw');
    await pumpScreen(
      tester,
      providerFor(FakeFrame()),
      screen,
      server: provider,
    );
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  Future<void> type(WidgetTester tester, String label, String text) async {
    await tester.enterText(find.widgetWithText(TextField, label), text);
    await tester.pumpAndSettle();
  }

  Finder button(String label) => find.widgetWithText(FilledButton, label);
  Object? bodyOf(String call) => server.bodies[server.calls.lastIndexOf(call)];
  Map<String, String> queryOf(String call) =>
      server.queries[server.calls.lastIndexOf(call)];
  Map<String, Object?> immich() => {
    'id': 3,
    'source': 'immich',
    'name': 'Home',
    'config': {
      'url': 'http://immich.local',
      'has_api_key': true,
      'memory_mode': 'all',
      'auto_sync_enabled': false,
      'auto_sync_interval_minutes': 60,
    },
  };

  group('an account', () {
    testWidgets('is added once the server reaches it', (tester) async {
      await open(tester, const AccountsScreen());
      await tap(tester, find.text('Add account'));
      await tap(tester, find.text('Immich'));
      expect(tester.widget<FilledButton>(button('Connect')).enabled, isFalse);
      await type(tester, 'Immich address', 'immich.local:2283');
      await type(tester, 'API key', 'k');
      await tap(tester, button('Connect'));
      expect(bodyOf('POST /api/connections'), {
        'source': 'immich',
        'name': 'Immich',
        'config': {'url': 'http://immich.local:2283', 'api_key': 'k'},
      });
      expect(find.byType(AccountsScreen), findsOneWidget);
      expect(find.textContaining('Connected'), findsOneWidget);
    });

    testWidgets('has the name it is given, also on another try', (
      tester,
    ) async {
      server.failing.add('POST /api/connections/90/test');
      await open(tester, const AccountsScreen());
      await tap(tester, find.text('Add account'));
      await tap(tester, find.text('Pexels'));
      await type(tester, 'Name (optional)', ' Nature ');
      await type(tester, 'API key', 'k');
      await tap(tester, button('Connect'));
      expect(server.connections.single['name'], 'Nature');
      server.failing.clear();
      await type(tester, 'Name (optional)', 'Forests');
      await tap(tester, button('Connect'));
      expect(find.byType(AccountsScreen), findsOneWidget);
      expect(find.text('Forests'), findsOneWidget);
    });

    testWidgets('that never worked is not left behind', (tester) async {
      server.testError = 'connection refused';
      await open(tester, const AccountsScreen());
      await tap(tester, find.text('Add account'));
      await tap(tester, find.text('Pexels'));
      await type(tester, 'API key', 'k');
      await tap(tester, button('Connect'));
      expect(find.text('connection refused'), findsOneWidget);
      // Another try is not another account
      await tap(tester, button('Connect'));
      expect(server.connections, hasLength(1));
      await tap(tester, find.byType(BackButton));
      expect(server.connections, isEmpty);
    });

    testWidgets('of a Synology asks for a code if it needs one', (
      tester,
    ) async {
      server
        ..testError = 'login failed with code: 403'
        ..testCode = '123456';
      await open(tester, const AccountsScreen());
      await tap(tester, find.text('Add account'));
      await tap(tester, find.text('Synology Photos'));
      await type(tester, 'Synology Photos address', 'https://nas:5001');
      await type(tester, 'Account', 'me');
      await type(tester, 'Password', 'secret');
      expect(find.textContaining('authenticator'), findsNothing);
      await tap(tester, button('Connect'));
      expect(find.textContaining('also needs a code'), findsOneWidget);
      await type(tester, 'Code from your authenticator app', '123456');
      await tap(tester, button('Connect'));
      expect(server.connections.single['connected'], isTrue);
    });

    testWidgets('of a Nextcloud signs in in the browser', (tester) async {
      server.nextcloudLogins = [
        {'state': 'pending'},
        {'state': 'done'},
      ];
      await open(tester, const AccountsScreen());
      await tap(tester, find.text('Add account'));
      await tap(tester, find.text('Nextcloud Memories'));
      await type(tester, 'Nextcloud Memories address', 'https://cloud.local');
      await tester.tap(button('Sign in'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.textContaining('grant access'), findsOneWidget);
      expect(server.calls, isNot(contains('POST /api/connections/90/test')));
      await tester.pump(const Duration(seconds: 2));
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
      expect(server.calls, contains('POST /api/connections/90/test'));
    });

    testWidgets('of Google is added on the web page', (tester) async {
      await open(tester, const AccountScreen.add(source: 'google_photos'));
      expect(find.byType(TextField), findsNothing);
      expect(button('Open the web page'), findsOneWidget);
    });

    testWidgets('has its settings changed one by one', (tester) async {
      server.connections = [immich()];
      await open(tester, const AccountsScreen());
      await tap(tester, find.text('Home'));
      expect(find.text('How often'), findsNothing);
      await tap(tester, find.text('Sync automatically'));
      expect(bodyOf('PUT /api/connections/3'), {
        'config': {'auto_sync_enabled': true},
      });
      expect(find.text('Every hour'), findsOneWidget);
      server.failing.add('PUT /api/connections/3');
      await tap(tester, find.text('Sync automatically'));
      expect(find.textContaining('Not saved'), findsOneWidget);
      expect(find.text('Every hour'), findsOneWidget);
    });

    testWidgets('has changes made in a row saved in turn', (tester) async {
      server.connections = [immich()];
      await open(tester, const AccountsScreen());
      await tap(tester, find.text('Home'));
      const save = 'PUT /api/connections/3';
      final gate = Completer<void>();
      server
        ..gates[save] = gate.future
        ..failingOnce.add(save);
      await tap(tester, find.text('Sync automatically'));
      expect(find.textContaining('For the Memories album'), findsOneWidget);
      await tap(tester, find.text('All years'));
      await tap(tester, find.text('Most recent year only').last);
      expect(server.calls.where((c) => c == save), hasLength(1));
      gate.complete();
      await tester.pumpAndSettle();
      bool on(String title) => tester
          .widget<SwitchListTile>(find.widgetWithText(SwitchListTile, title))
          .value;
      // The first failed, which leaves the second alone
      expect(on('Sync automatically'), isFalse);
      expect(find.text('Most recent year only'), findsOneWidget);
      expect(bodyOf(save), {
        'config': {'memory_mode': 'latest'},
      });
    });

    testWidgets('of a Nextcloud is shown signed in once it is', (tester) async {
      server
        ..connections = [
          {
            'id': 3,
            'source': 'nextcloud_memories',
            'name': 'Cloud',
            'connected': false,
            'config': {'url': 'https://cloud.local'},
          },
        ]
        ..nextcloudLogins = [
          {'state': 'pending'},
        ];
      await open(tester, const AccountsScreen());
      await tap(tester, find.text('Cloud'));
      expect(find.text('Sign out'), findsNothing);
      await tester.tap(button('Sign in'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      // Given up and begun again before the first notices
      await tester.tap(find.text('Cancel'));
      await tester.pump();
      await tester.tap(button('Sign in'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 1500));
      expect(find.text('Cancel'), findsOneWidget);
      server.nextcloudLogins = [
        {'state': 'done'},
      ];
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
      expect(find.text('Sign out'), findsOneWidget);
    });

    testWidgets('that was given up stays so when it answers', (tester) async {
      server.nextcloudLogins = [
        {'state': 'done'},
      ];
      final gate = Completer<void>();
      server.gates['POST /api/connections/90/test'] = gate.future;
      await open(tester, const AccountsScreen());
      await tap(tester, find.text('Add account'));
      await tap(tester, find.text('Nextcloud Memories'));
      await type(tester, 'Nextcloud Memories address', 'https://cloud.local');
      await tester.tap(button('Sign in'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 3));
      await tester.pump();
      expect(server.calls, contains('POST /api/connections/90/test'));
      await tester.tap(find.text('Cancel'));
      gate.complete();
      await tester.pumpAndSettle();
      expect(find.byType(AccountScreen), findsOneWidget);
      expect(button('Sign in'), findsOneWidget);
    });

    testWidgets('keeps its key when another address is tried', (tester) async {
      server.connections = [immich()];
      await open(tester, const AccountsScreen());
      await tap(tester, find.text('Home'));
      expect(find.textContaining('Leave it empty'), findsOneWidget);
      await tap(tester, button('Save and test'));
      expect((bodyOf('PUT /api/connections/3')! as Map)['config'], {
        'url': 'http://immich.local',
        'api_key': '',
      });
    });

    testWidgets('in use says who uses it', (tester) async {
      server
        ..connections = [immich()]
        ..inUse = 'the album "X" is used by 1 frame: Study.';
      await open(tester, const AccountsScreen());
      await tap(tester, find.text('Home'));
      await tap(tester, find.text('Remove this account'));
      await tap(tester, button('Remove'));
      expect(find.textContaining('used by 1 frame'), findsOneWidget);
      server.inUse = null;
      // The message covers the button until it is gone
      await tester.pump(const Duration(seconds: 10));
      await tester.pumpAndSettle();
      await tap(tester, find.text('Remove this account'));
      await tap(tester, button('Remove'));
      expect(find.byType(AccountsScreen), findsOneWidget);
      expect(server.connections, isEmpty);
    });
  });

  group('photos of Google', () {
    setUp(() {
      server.connections = [
        {'id': 4, 'source': 'google_photos', 'name': 'Me'},
      ];
    });

    Future<void> pick(WidgetTester tester) async {
      await open(tester, const Scaffold(body: ServerGallery()));
      await tap(tester, find.byKey(const ValueKey('conn:4')));
      await tester.tap(find.text('Choose photos'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
    }

    testWidgets('are chosen in the browser and copied', (tester) async {
      server
        ..picks = [false, true]
        ..copies = [
          {'status': 'listing'},
          {'status': 'downloading', 'total': 5, 'processed': 2},
          {'status': 'done', 'total': 5, 'processed': 5},
        ];
      await pick(tester);
      expect(find.textContaining('in your browser'), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
      await tester.pump();
      expect(find.text('Getting photos…'), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
      await tester.pump();
      expect(find.text('Getting photo 2 of 5…'), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(find.text('Choose photos'), findsOneWidget);
      expect(
        server.calls,
        contains('POST /api/connections/4/google/picker/process/s%201'),
      );
    });

    testWidgets('that fail to copy say so', (tester) async {
      server.copies = [
        {'status': 'error', 'error': 'disk full'},
      ];
      await pick(tester);
      await tester.pumpAndSettle();
      expect(find.textContaining('disk full'), findsOneWidget);
    });
  });

  testWidgets('an account no longer connected says so', (tester) async {
    server.connections = [
      {'id': 3, 'source': 'immich', 'name': 'Home', 'connected': false},
    ];
    await open(tester, const Scaffold(body: ServerGallery()));
    await tap(tester, find.byKey(const ValueKey('conn:3')));
    expect(find.text('Not connected'), findsOneWidget);
    expect(find.text('Choose albums'), findsNothing);
    await tap(tester, find.byTooltip('Account'));
    expect(find.byType(AccountScreen), findsOneWidget);
  });

  group('an album of the gallery', () {
    setUp(() {
      server.albums = [
        {'id': 1, 'name': 'Holidays', 'source': 'gallery'},
      ];
    });

    Future<void> look(WidgetTester tester) async {
      await open(tester, const Scaffold(body: ServerGallery()));
      await tap(tester, find.byKey(const ValueKey('gallery')));
      expect(find.byTooltip('Rename the album'), findsNothing);
      await tap(tester, find.widgetWithText(ChoiceChip, 'Holidays'));
    }

    testWidgets('is renamed', (tester) async {
      await look(tester);
      await tap(tester, find.byTooltip('Rename the album'));
      await type(tester, 'Name', 'Japan');
      await tap(tester, button('Save'));
      expect(find.widgetWithText(ChoiceChip, 'Japan'), findsOneWidget);
      server.failing.add('PUT /api/gallery/albums/1');
      await tap(tester, find.byTooltip('Rename the album'));
      await type(tester, 'Name', 'Kyoto');
      await tap(tester, button('Save'));
      expect(find.textContaining('Could not rename the album:'), findsOne);
    });

    testWidgets('is deleted without its photos, unless asked to', (
      tester,
    ) async {
      await look(tester);
      await tap(tester, find.byTooltip('Delete the album'));
      expect(
        tester.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value,
        isFalse,
      );
      await tap(tester, button('Delete'));
      expect(server.albums, isEmpty);
      expect(queryOf('DELETE /api/gallery/albums/1'), isEmpty);
      expect(find.widgetWithText(ChoiceChip, 'Holidays'), findsNothing);
    });
  });

  testWidgets('an album of the gallery is deleted with its photos', (
    tester,
  ) async {
    server.albums = [
      {'id': 1, 'name': 'Holidays', 'source': 'gallery'},
    ];
    await open(tester, const Scaffold(body: ServerGallery()));
    await tap(tester, find.byKey(const ValueKey('gallery')));
    await tap(tester, find.widgetWithText(ChoiceChip, 'Holidays'));
    await tap(tester, find.byTooltip('Delete the album'));
    await tap(tester, find.text('Delete its photos too'));
    await tap(tester, button('Delete'));
    expect(queryOf('DELETE /api/gallery/albums/1'), {'photos': 'true'});
  });

  testWidgets('the gallery is emptied once sure, and nothing else', (
    tester,
  ) async {
    Map<String, Object?> photo(int id, String source) => {
      'id': id,
      'source': source,
      'width': 40,
      'height': 24,
    };
    server.photos = [
      photo(1, 'gallery'),
      photo(2, 'gallery'),
      photo(3, 'immich'),
    ];
    await open(tester, const Scaffold(body: ServerGallery()));
    await tap(tester, find.byKey(const ValueKey('gallery')));
    Future<void> ask() async {
      await tap(tester, find.byType(PopupMenuButton<void>));
      await tap(tester, find.text('Delete all photos…'));
    }

    await ask();
    await tap(tester, find.text('Cancel'));
    expect(server.calls, isNot(contains('DELETE /api/gallery/photos')));
    await ask();
    await tap(tester, button('Delete all'));
    expect(queryOf('DELETE /api/gallery/photos'), {'source': 'gallery'});
    expect(server.photos.single['id'], 3);
    // Nothing left to delete
    expect(find.byType(PopupMenuButton<void>), findsNothing);
  });

  group("the server's settings", () {
    testWidgets('keep secrets to themselves', (tester) async {
      server.secrets = {'openai_api_key'};
      await open(tester, const ServerSettingsScreen.ai());
      expect(find.textContaining('Leave it empty'), findsOneWidget);
      expect(tester.widget<FilledButton>(button('Save')).enabled, isFalse);
      await type(tester, 'Google Gemini API key', 'g');
      await tap(tester, button('Save'));
      expect(bodyOf('POST /api/settings'), {
        'settings': {'google_api_key': 'g'},
      });
      await tap(tester, find.byTooltip('Remove the OpenAI API key'));
      await tap(tester, button('Remove'));
      expect(server.secrets, {'google_api_key'});
    });

    testWidgets('try Home Assistant once saved', (tester) async {
      server.homeAssistantError = 'token rejected';
      await open(tester, const ServerSettingsScreen.homeAssistant());
      await type(tester, 'Home Assistant address', 'ha.local:8123');
      await type(tester, 'Access token', 't');
      await tap(tester, button('Save'));
      expect(server.settings['home_assistant_url'], 'http://ha.local:8123');
      expect(find.text('token rejected'), findsOneWidget);
      server.homeAssistantError = null;
      await tap(tester, find.text('Check the connection'));
      expect(find.textContaining('it can wake frames'), findsOneWidget);
    });

    testWidgets('ask for nothing the server has by itself', (tester) async {
      server.inHomeAssistant = true;
      await open(tester, const ServerSettingsScreen.homeAssistant());
      expect(find.byType(TextField), findsNothing);
      expect(find.text('Check the connection'), findsOneWidget);
    });

    testWidgets('choose what happens to photos of the bot', (tester) async {
      server
        ..secrets = {'telegram_bot_token'}
        ..settings = {'telegram_target_device_id': '2'}
        ..frames = [
          {'id': 1, 'name': 'Study', 'host': 'a'},
          {'id': 2, 'name': 'Hall', 'host': 'b'},
        ];
      await open(tester, const ServerSettingsScreen.telegram());
      expect(find.text('Study'), findsNothing);
      await tap(tester, find.text('Show them on frames at once'));
      await tap(tester, find.text('Study'));
      expect(server.settings, {
        'telegram_push_enabled': 'true',
        'telegram_target_device_id': '2,1',
      });
      // One after the other, though the first takes long
      final gate = Completer<void>();
      server.gates['POST /api/settings'] = gate.future;
      await tap(tester, find.text('Study'));
      await tap(tester, find.text('Hall'));
      expect(
        server.calls.where((c) => c == 'POST /api/settings'),
        hasLength(3),
      );
      gate.complete();
      await tester.pumpAndSettle();
      expect(server.settings['telegram_target_device_id'], '');
      await tap(tester, find.text('Hall'));
      server.failing.add('POST /api/settings');
      await tap(tester, find.text('Hall'));
      expect(
        tester
            .widget<CheckboxListTile>(
              find.widgetWithText(CheckboxListTile, 'Hall'),
            )
            .value,
        isTrue,
      );
    });
  });

  group('the account signed in with', () {
    testWidgets('changes its name and password', (tester) async {
      await open(tester, const ServerAccountScreen());
      await tap(tester, find.text('Username'));
      await type(tester, 'New username', 'me');
      await type(tester, 'Current password', 'nope');
      await tap(tester, button('Save'));
      expect(find.text('wrong password'), findsOneWidget);
      expect(provider.username, 'admin');
      await type(tester, 'Current password', 'pw');
      await tap(tester, button('Save'));
      expect(provider.username, 'me');
      expect(find.text('me'), findsOneWidget);

      await tap(tester, find.text('Change the password'));
      await type(tester, 'New password', 'a');
      await type(tester, 'New password again', 'b');
      await type(tester, 'Current password', 'pw');
      expect(find.text('Not the same'), findsOneWidget);
      expect(tester.widget<FilledButton>(button('Save')).enabled, isFalse);
      await type(tester, 'New password again', 'a');
      await tap(tester, button('Save'));
      expect(bodyOf('POST /api/auth/account'), {
        'old_password': 'pw',
        'new_username': '',
        'new_password': 'a',
      });
    });

    testWidgets('is signed out elsewhere', (tester) async {
      server.sessions = [
        {
          'id': 5,
          'user_agent':
              'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) '
              'AppleWebKit/537.36 (KHTML, like Gecko) Chrome/1 Safari/537.36',
          'ip': '10.0.0.2',
        },
        {'id': 7, 'user_agent': 'Dart/3.9 (dart:io)', 'ip': '10.0.0.3'},
      ];
      await open(tester, const ServerAccountScreen());
      expect(find.text('This app'), findsOneWidget);
      expect(find.text('Chrome on Mac'), findsOneWidget);
      await tap(tester, find.widgetWithText(TextButton, 'Sign out'));
      await tap(tester, button('Sign out'));
      expect(server.sessions.single['id'], 7);
    });
  });

  group('the tokens of frames', () {
    setUp(() {
      server
        ..frames = [
          {'id': 1, 'name': 'Study', 'host': 'a'},
          {'id': 2, 'name': 'Hall', 'host': 'b'},
        ]
        ..accessTokens = [
          {
            'id': 7,
            'name': 'By hand',
            'device_id': null,
            'created_at': '2026-12-03T12:00:00Z',
          },
          {'id': 8, 'name': 'Old one', 'device_id': 9},
        ];
    });

    testWidgets('are listed, given to a frame and revoked', (tester) async {
      await open(tester, const AppSettingsScreen(bottomBar: SizedBox()));
      await tap(tester, find.text('Access tokens'));
      expect(find.textContaining('No frame chosen, since'), findsOneWidget);
      expect(find.text('A frame that was removed'), findsOneWidget);

      await tap(tester, find.text('By hand'));
      await tap(tester, find.text('Hall'));
      expect(bodyOf('PUT /api/auth/tokens/7'), {'device_id': 2});
      expect(find.textContaining('Hall, since'), findsOneWidget);
      await tap(tester, find.text('By hand'));
      await tap(tester, find.text('None'));
      expect(bodyOf('PUT /api/auth/tokens/7'), {'device_id': null});

      await tap(tester, find.widgetWithText(TextButton, 'Revoke').last);
      expect(find.text('Revoke Old one?'), findsOneWidget);
      await tap(tester, find.text('Cancel'));
      expect(server.accessTokens, hasLength(2));
      await tap(tester, find.widgetWithText(TextButton, 'Revoke').last);
      await tap(tester, button('Revoke'));
      expect(server.accessTokens.single['id'], 7);
      expect(find.text('Old one'), findsNothing);
    });

    testWidgets('are made and shown once, to be copied', (tester) async {
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String;
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      await open(tester, const ServerTokensScreen());
      await tap(tester, find.text('New token'));
      expect(tester.widget<FilledButton>(button('Create')).enabled, isFalse);
      await type(tester, 'Name', ' Kitchen ');
      await tap(tester, find.byType(DropdownButtonFormField<int?>));
      await tap(tester, find.text('Study').last);
      await tap(tester, button('Create'));
      expect(bodyOf('POST /api/auth/tokens'), {
        'name': 'Kitchen',
        'device_id': 1,
      });
      expect(find.text('new-token'), findsOneWidget);
      await tap(tester, button('Copy'));
      expect(copied, 'new-token');
      expect(find.text('new-token'), findsNothing);
      expect(find.text('Kitchen'), findsOneWidget);
    });

    testWidgets('can be for an agent that builds pages', (tester) async {
      Future<void> users() async {
        await open(tester, const ServerTokensScreen());
        await tap(tester, find.text('New token'));
        await tap(tester, find.byType(DropdownButtonFormField<int?>));
      }

      // This server is too old for it
      await users();
      expect(find.text('AI agent, for pages'), findsNothing);
      expect(find.text('AI agent, for pages and frames'), findsNothing);
      await tap(tester, find.text('None').last);
      await tap(tester, find.text('Cancel'));

      server.frames.first['page_id'] = null;
      await users();
      await tap(tester, find.text('AI agent, for pages').last);
      expect(find.textContaining("can't delete pages"), findsOneWidget);
      await type(tester, 'Name', 'Agent');
      await tap(tester, button('Create'));
      expect(bodyOf('POST /api/auth/tokens'), {
        'name': 'Agent',
        'device_id': null,
        'scope': 'pages',
      });
      await tap(tester, find.text('Close'));
      expect(find.textContaining('AI agent, for pages, since'), findsOneWidget);
      // It can't be given to a frame
      await tap(tester, find.text('Agent'));
      expect(find.text('Frame of Agent'), findsNothing);
      await tap(tester, find.widgetWithText(TextButton, 'Revoke').last);
      expect(find.textContaining('no longer use your server'), findsOneWidget);
      await tap(tester, find.text('Cancel').last);

      await tap(tester, find.text('New token'));
      await tap(tester, find.byType(DropdownButtonFormField<int?>));
      await tap(tester, find.text('AI agent, for pages and frames').last);
      expect(find.textContaining('the names of your albums'), findsOneWidget);
      await type(tester, 'Name', 'Helper');
      await tap(tester, button('Create'));
      expect(
        server.calls.where((c) => c == 'POST /api/auth/tokens'),
        hasLength(2),
      );
      await tap(tester, find.text('Close'));
      expect(
        find.textContaining('AI agent, for pages and frames, since'),
        findsOneWidget,
      );

      await tap(tester, find.text('New token'));
      await tap(tester, find.byType(DropdownButtonFormField<int?>));
      await tap(tester, find.text('AI agent, for widgets').last);
      expect(find.textContaining('with made-up data'), findsOneWidget);
      await type(tester, 'Name', 'Maker');
      await tap(tester, button('Create'));
      expect(server.bodies[server.calls.lastIndexOf('POST /api/auth/tokens')], {
        'name': 'Maker',
        'device_id': null,
        'scope': 'widgets',
      });
      await tap(tester, find.text('Close'));
    });

    testWidgets('say what went wrong', (tester) async {
      server.failing.add('GET /api/auth/tokens');
      await open(tester, const ServerTokensScreen());
      expect(find.text('New token'), findsNothing);
      server.failing.clear();
      await tap(tester, button('Try again'));
      expect(find.text('By hand'), findsOneWidget);
      server.failing.add('DELETE /api/auth/tokens/7');
      await tap(tester, find.widgetWithText(TextButton, 'Revoke').first);
      await tap(tester, button('Revoke'));
      expect(find.textContaining('Not revoked: '), findsOneWidget);
      expect(find.text('By hand'), findsOneWidget);
    });

    testWidgets('are not shown as before if they cannot be read again', (
      tester,
    ) async {
      await open(tester, const ServerTokensScreen());
      server.failing.add('GET /api/auth/tokens');
      await tap(tester, find.widgetWithText(TextButton, 'Revoke').first);
      await tap(tester, button('Revoke'));
      expect(find.text('By hand'), findsNothing);
      expect(button('Try again'), findsOneWidget);
    });

    testWidgets('notice a login that ended', (tester) async {
      await open(tester, const AppSettingsScreen(bottomBar: SizedBox()));
      server.tokens.clear();
      await tap(tester, find.text('Access tokens'));
      expect(provider.isConnected, isFalse);
    });

    testWidgets('are all revoked with every login', (tester) async {
      await open(tester, const AppSettingsScreen(bottomBar: SizedBox()));
      await tap(tester, find.text('Access tokens'));
      await tap(tester, find.text('Revoke all tokens'));
      await tap(tester, button('Revoke all'));
      expect(server.calls, contains('POST /api/auth/rotate-secret'));
      expect(provider.isConnected, isFalse);
      expect(find.text('Sign in again'), findsOneWidget);
      expect(find.textContaining('All tokens are revoked'), findsOneWidget);
    });
  });

  testWidgets('a new server gets its first account', (tester) async {
    server.initialized = false;
    await open(tester, const ServerScreen(), connect: false);
    await type(tester, 'Server address', 'nas.local');
    await tap(tester, button('Sign in'));
    expect(find.textContaining('This server is new'), findsOneWidget);
    await tap(tester, button('Create the account'));
    expect(find.text('Choose a username and password.'), findsOneWidget);
    await type(tester, 'Username', 'me');
    await type(tester, 'Password', 'pw');
    await tap(tester, button('Create the account'));
    expect(provider.isConnected, isTrue);
    expect(find.text('Signed in as me'), findsOneWidget);
  });

  group('a frame on the server', () {
    setUp(() {
      server.frames = [
        {
          'id': 1,
          'name': 'Study',
          'host': '10.0.0.9',
          'battery_level': 40,
          'battery_reported_at': '2026-01-01T08:00:00Z',
          'firmware_version': '2.27.0',
        },
      ];
    });

    testWidgets('that the app does not have is looked after', (tester) async {
      await open(tester, const ServerScreen());
      await tap(tester, find.text('Study'));
      expect(find.text('40% when last reported'), findsOneWidget);
      expect(find.text('2.27.0'), findsOneWidget);
      await tap(tester, find.text('Frame password'));
      await type(tester, 'Password', 'bad');
      await tap(tester, button('Save'));
      expect(find.textContaining('rejected this password'), findsOneWidget);
      await tap(tester, find.text('Frame password'));
      await type(tester, 'Password', ' good');
      await tap(tester, button('Save'));
      expect(bodyOf('PUT /api/devices/1/http-password'), {
        'http_password': ' good',
      });
      expect(find.text('The server has one'), findsOneWidget);
      await tap(tester, find.text('Forget the password'));
      expect(bodyOf('PUT /api/devices/1/http-password'), {'http_password': ''});
      expect(find.text('Forget the password'), findsNothing);
      await tap(tester, find.text('Frame password'));
      await type(tester, 'Password', ' good');
      await tap(tester, button('Save'));
      // The password would go to whatever is there
      await tap(tester, find.text('Host / IP'));
      await type(tester, 'Name or IP address', '10.0.0.10');
      await tap(tester, button('Save'));
      expect(find.text('Use another address?'), findsOneWidget);
      await tap(tester, button('Use it'));
      expect(server.frames.single['host'], '10.0.0.10');
    });

    testWidgets('is added to the app without waking it', (tester) async {
      server.frames = [
        ...server.frames,
        {'id': 2, 'name': 'Hall', 'host': 'hall.local'},
      ];
      await open(tester, const ServerScreen());
      expect(find.text('Others on this server'), findsOne);
      await tap(tester, find.text('Add all to this app'));
      expect(find.text('Others on this server'), findsNothing);
      expect(find.text('On this server'), findsNWidgets(2));
      expect((await SavedDevices.load()).map((d) => d.name), ['Study', 'Hall']);
    });

    testWidgets('is not offered if the app has it by another address', (
      tester,
    ) async {
      server.frames = [
        {'id': 1, 'name': 'Study', 'host': '10.0.0.9', 'frame_id': 'aa'},
        {'id': 2, 'name': 'Hall', 'host': '10.0.0.8', 'frame_id': 'bb'},
        {'id': 3, 'name': '', 'host': 'den.local:8080'},
      ];
      const hall = Device(name: 'Big hall', host: 'hall.local');
      await SavedDevices.save([
        const Device(name: 'Study', host: 'study.local'),
        hall,
      ]);
      // Known by what wakes it only
      await SavedDevices.cacheWakeRadio(hall, 'bb', (
        mac: '',
        name: 'PhotoFrame-BB',
        mode: WakeMode.pulse,
      ));
      await open(tester, const ServerScreen());
      expect(find.text('Not on this server'), findsNothing);
      expect(find.text('Add to app'), findsOne);
      // Its port is part of its address, and it has no name to go by
      await tap(tester, find.text('Add to app'));
      expect(find.text('Others on this server'), findsNothing);
      expect(find.text('Not on this server'), findsNothing);
      expect(await SavedDevices.load(), hasLength(3));
    });

    testWidgets('is removed', (tester) async {
      await open(tester, const ServerScreen());
      await tap(tester, find.text('Study'));
      await tap(tester, find.text('Remove from the server'));
      await tap(tester, button('Remove'));
      expect(server.frames, isEmpty);
      expect(find.byType(ServerScreen), findsOneWidget);
      expect(find.text('Study'), findsNothing);
    });
  });
}
