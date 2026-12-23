import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:mocktail/mocktail.dart';
import 'package:roslibdart/roslibdart.dart';

import 'package:ota_monitor/controller/ota_server_config_controller.dart';
import 'package:ota_monitor/main.dart'
    show applyOtaServerConfig, ensureOtaServerConfigController;

class _MockRos extends Mock implements Ros {}

class _MockTopic extends Mock implements Topic {}

/// Captures what the controller published and lets a test hand back a
/// response, standing in for the Manager on the other end of rosbridge.
class _FakeWire {
  _FakeWire() {
    pub = _MockTopic();
    sub = _MockTopic();
    when(() => pub.advertise()).thenAnswer((_) async {});
    when(() => pub.publish(any())).thenAnswer((invocation) async {
      published.add(invocation.positionalArguments[0] as Map<String, dynamic>);
    });
    when(() => sub.subscribe(any())).thenAnswer((invocation) async {
      _handler = invocation.positionalArguments[0] as SubscribeHandler;
    });
  }

  late final _MockTopic pub;
  late final _MockTopic sub;
  final List<Map<String, dynamic>> published = [];
  SubscribeHandler? _handler;

  /// Topic factory for [OtaServerConfigController]: the request topic becomes
  /// the publisher, anything else the response subscription.
  Topic factory(Ros ros, String name, String type) =>
      name == OtaServerConfigController.topicSetServerConfig ? pub : sub;

  /// Deliver a Manager response for request [id].
  Future<void> respond({required int id, required int retCode}) async {
    await _handler?.call(<String, dynamic>{'id': id, 'ret_code': retCode});
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  registerFallbackValue(<String, dynamic>{});
  registerFallbackValue((Map<String, dynamic> _) async {});

  tearDown(Get.reset);

  group('OtaServerConfigController', () {
    test('apply publishes url/token and resolves true on SUCCESS', () async {
      // Given: a controller wired to a fake Manager
      final wire = _FakeWire();
      final c = OtaServerConfigController(
        ros: _MockRos(),
        topicFactory: wire.factory,
      );
      await c.setup();

      // When: an operator applies a url + token, and the Manager accepts
      final pending = c.apply(url: 'https://cd.obigo.com', token: 'tok');
      await Future<void>.delayed(Duration.zero);
      await wire.respond(id: 1, retCode: 1);

      // Then: the values went out verbatim and the apply succeeded
      expect(await pending, isTrue);
      expect(wire.published.single, {
        'id': 1,
        'url': 'https://cd.obigo.com',
        'token': 'tok',
      });
      expect(c.lastSucceeded, isTrue);
    });

    test('apply resolves false when the Manager rejects', () async {
      final wire = _FakeWire();
      final c = OtaServerConfigController(
        ros: _MockRos(),
        topicFactory: wire.factory,
      );
      await c.setup();

      final pending = c.apply(token: 'expired');
      await Future<void>.delayed(Duration.zero);
      await wire.respond(id: 1, retCode: 0); // not SUCCESS

      expect(await pending, isFalse);
      expect(c.lastMessage, contains('rejected'));
    });

    test('apply with both fields empty is rejected without publishing',
        () async {
      final wire = _FakeWire();
      final c = OtaServerConfigController(
        ros: _MockRos(),
        topicFactory: wire.factory,
      );
      await c.setup();

      expect(await c.apply(), isFalse);
      expect(wire.published, isEmpty);
    });

    test('ros getter exposes the instance the controller is bound to', () {
      final ros = _MockRos();
      expect(OtaServerConfigController(ros: ros).ros, same(ros));
    });
  });

  group('ensureOtaServerConfigController', () {
    test('returns null while no Ros is registered', () async {
      // Given: rosbridge has not connected, so nothing registered Ros
      // Then: there is nothing to publish through
      expect(await ensureOtaServerConfigController(), isNull);
      expect(await applyOtaServerConfig(token: 'tok'), isFalse);
    });

    test('creates a controller from the shared Ros without the panel', () async {
      // Given: only the launcher is running — OTA Monitor was never opened,
      // so no controller was ever registered by its initState.
      Get.put<Ros>(_MockRos());
      expect(Get.isRegistered<OtaServerConfigController>(), isFalse);

      // When: the launcher's Settings asks for the controller
      final c = await ensureOtaServerConfigController();

      // Then: it exists and is registered for later callers
      expect(c, isNotNull);
      expect(Get.isRegistered<OtaServerConfigController>(), isTrue);
    });

    test('reuses the controller while Ros is unchanged', () async {
      Get.put<Ros>(_MockRos());

      final first = await ensureOtaServerConfigController();
      final second = await ensureOtaServerConfigController();

      expect(second, same(first));
    });

    test('recreates the controller when a reconnect swapped Ros', () async {
      Get.put<Ros>(_MockRos());
      final first = await ensureOtaServerConfigController();

      // When: a rosUrl change replaced the global Ros instance
      Get.replace<Ros>(_MockRos());
      final second = await ensureOtaServerConfigController();

      // Then: the stale controller is not handed back — it would publish into
      // the closed socket.
      expect(second, isNot(same(first)));
      expect(second!.ros, same(Get.find<Ros>()));
    });
  });
}
