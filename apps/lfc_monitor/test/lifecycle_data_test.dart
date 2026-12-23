// Unit tests for lfc_monitor's IDL ↔ wire enums.
//
// These enums are hand-mirrored from idl/dds/lifecycle/LifecycleCommon.idl
// (declaration-order-stamped integers). A mismatch with the IDL would
// silently mis-label live samples, so these tests pin every int↔enum↔label
// mapping as a regression guard.

import 'package:flutter_test/flutter_test.dart';
import 'package:lfc_monitor/data/lifecycle_data.dart';

void main() {
  group('ServiceState', () {
    test('fromInt maps IDL declaration order', () {
      expect(ServiceState.fromInt(0), ServiceState.notRunning);
      expect(ServiceState.fromInt(1), ServiceState.initializing);
      expect(ServiceState.fromInt(2), ServiceState.running);
      expect(ServiceState.fromInt(3), ServiceState.runningNoResponse);
      expect(ServiceState.fromInt(4), ServiceState.terminating);
    });

    test('fromInt falls back to unknown for null / out-of-range', () {
      expect(ServiceState.fromInt(null), ServiceState.unknown);
      expect(ServiceState.fromInt(99), ServiceState.unknown);
      expect(ServiceState.fromInt(-1), ServiceState.unknown);
    });

    test('labels match the IDL string form', () {
      expect(ServiceState.notRunning.label, 'NOT_RUNNING');
      expect(ServiceState.initializing.label, 'INITIALIZING');
      expect(ServiceState.running.label, 'RUNNING');
      expect(ServiceState.runningNoResponse.label, 'RUNNING_NO_RESPONSE');
      expect(ServiceState.terminating.label, 'TERMINATING');
      expect(ServiceState.unknown.label, 'UNKNOWN');
    });
  });

  group('ServiceMode', () {
    test('fromInt + value round-trip', () {
      expect(ServiceMode.fromInt(0), ServiceMode.normal);
      expect(ServiceMode.fromInt(1), ServiceMode.otaMode);
      expect(ServiceMode.fromInt(null), ServiceMode.normal);
      expect(ServiceMode.normal.value, 0);
      expect(ServiceMode.otaMode.value, 1);
      expect(ServiceMode.normal.label, 'NORMAL');
      expect(ServiceMode.otaMode.label, 'OTA_MODE');
    });
  });

  group('ContainerState', () {
    test('fromInt maps IDL declaration order', () {
      expect(ContainerState.fromInt(1), ContainerState.stopped);
      expect(ContainerState.fromInt(2), ContainerState.running);
      expect(ContainerState.fromInt(3), ContainerState.paused);
    });

    test('fromInt falls back to unknownState for 0 / null / out-of-range', () {
      expect(ContainerState.fromInt(0), ContainerState.unknownState);
      expect(ContainerState.fromInt(null), ContainerState.unknownState);
      expect(ContainerState.fromInt(7), ContainerState.unknownState);
    });

    test('labels', () {
      expect(ContainerState.stopped.label, 'STOPPED');
      expect(ContainerState.running.label, 'RUNNING');
      expect(ContainerState.paused.label, 'PAUSED');
      expect(ContainerState.unknownState.label, 'UNKNOWN');
    });
  });

  group('RecoveryPolicy', () {
    test('fromInt maps IDL declaration order', () {
      expect(RecoveryPolicy.fromInt(0), RecoveryPolicy.defaultPolicy);
      expect(RecoveryPolicy.fromInt(1), RecoveryPolicy.always);
      expect(RecoveryPolicy.fromInt(2), RecoveryPolicy.onFailure);
      expect(RecoveryPolicy.fromInt(3), RecoveryPolicy.onSuccess);
      expect(RecoveryPolicy.fromInt(4), RecoveryPolicy.onNotResponding);
      expect(RecoveryPolicy.fromInt(5), RecoveryPolicy.manual);
      expect(RecoveryPolicy.fromInt(null), RecoveryPolicy.defaultPolicy);
    });

    test('value is the inverse of fromInt', () {
      for (final p in RecoveryPolicy.values) {
        expect(RecoveryPolicy.fromInt(p.value), p);
      }
    });

    test('fromLabel round-trips every label', () {
      for (final p in RecoveryPolicy.values) {
        expect(RecoveryPolicy.fromLabel(p.label), p);
      }
      // Unknown label → defaultPolicy.
      expect(RecoveryPolicy.fromLabel('NOPE'), RecoveryPolicy.defaultPolicy);
      expect(RecoveryPolicy.fromLabel(null), RecoveryPolicy.defaultPolicy);
    });
  });

  group('MwType', () {
    test('value mapping', () {
      expect(MwType.ros2.value, 0);
      expect(MwType.agl.value, 1);
      expect(MwType.autosar.value, 2);
    });
  });

  group('LifecycleEvent 상세', () {
    LifecycleEvent mk(LifecycleEventKind kind,
            {String? detail, EventSource source = EventSource.notified,
            Map<String, String> details = const {}}) =>
        LifecycleEvent(
          timestamp: DateTime(2026, 12, 11),
          serviceName: 'x',
          from: ServiceState.notRunning,
          to: ServiceState.running,
          kind: kind,
          detail: detail,
          source: source,
          details: details,
        );

    test('기본 출처는 notify, 상세는 비어 있다', () {
      final e = mk(LifecycleEventKind.stateChange);
      expect(e.source, EventSource.notified);
      expect(e.details, isEmpty);
      expect(e.toLogLine(), 'event: x: NOT_RUNNING → RUNNING [MMF notify]');
    });

    test('toLogLine 은 상세를 k=v 로 잇는다', () {
      final e = mk(LifecycleEventKind.ctrlStartServiceResponse,
          detail: 'SUCCESS',
          source: EventSource.responded,
          details: const {'latency': '5 ms', 'attempt': '1'});
      expect(e.toLogLine(),
          'event: ctrl start svc  x  SUCCESS [ctrl response] latency=5 ms attempt=1');
    });

    test('isFailure: FAILED·BLOCKED 문구 또는 blocked 출처', () {
      expect(mk(LifecycleEventKind.updateList, detail: 'SUCCESS').isFailure, isFalse);
      expect(mk(LifecycleEventKind.updateList).isFailure, isFalse);
      expect(mk(LifecycleEventKind.updateList, detail: 'FAILED (ret=1)').isFailure, isTrue);
      expect(mk(LifecycleEventKind.updateList, detail: 'BLOCKED — x').isFailure, isTrue);
      expect(mk(LifecycleEventKind.updateList, source: EventSource.blocked).isFailure,
          isTrue);
    });

    test('isContainerTarget: 컨테이너 종류만 true', () {
      expect(mk(LifecycleEventKind.containerStateChange).isContainerTarget, isTrue);
      expect(mk(LifecycleEventKind.ctrlStartContainerResponse).isContainerTarget, isTrue);
      expect(mk(LifecycleEventKind.ctrlStopContainerResponse).isContainerTarget, isTrue);
      expect(mk(LifecycleEventKind.ctrlStartServiceResponse).isContainerTarget, isFalse);
    });

    test('EventSource 표시 문구', () {
      expect(EventSource.values.map((s) => s.tag),
          ['req', 'notify', 'report', 'resp', 'blocked']);
      expect(EventSource.requested.label, contains('before MMF confirms'));
      expect(EventSource.reported.label, contains('periodic'));
    });
  });

  test('visibleExitCode: null·-1·0 은 숨기고 나머지는 그대로', () {
    expect(visibleExitCode(null), isNull);
    expect(visibleExitCode(-1), isNull);
    expect(visibleExitCode(0), isNull);
    expect(visibleExitCode(255), 255);
  });

  group('종료 코드 의미', () {
    test('정해진 코드', () {
      expect(exitCodeMeaning(0), 'success');
      expect(exitCodeMeaning(1), 'general error');
      expect(exitCodeMeaning(2), contains('invalid argument'));
      expect(exitCodeMeaning(125), contains('docker run failed'));
      expect(exitCodeMeaning(126), contains('cannot execute'));
      expect(exitCodeMeaning(127), 'command not found');
      expect(exitCodeMeaning(255), contains('exit(-1)'));
    });

    test('128+N 은 신호 N, 이름을 아는 신호는 이름까지', () {
      expect(exitCodeMeaning(143), 'killed by signal 15 (SIGTERM — terminated (docker stop / shutdown))');
      expect(exitCodeMeaning(134), contains('SIGABRT'));
      expect(exitCodeMeaning(130), contains('SIGINT'));
      expect(exitCodeMeaning(150), 'killed by signal 22');
    });

    test('그 밖의 값', () {
      expect(exitCodeMeaning(3), 'application-defined error');
      expect(exitCodeMeaning(200), 'application-defined error');
      expect(exitCodeMeaning(-5), 'abnormal / unknown');
      expect(describeExitCode(127), '127: command not found');
    });
  });
}
