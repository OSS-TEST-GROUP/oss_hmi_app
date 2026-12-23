import 'package:flutter/foundation.dart';

import 'log_record.dart';

/// 최근 로그를 메모리에 [capacity] 건까지 들고 있는 버퍼. 화면 로그 창이 이걸 본다.
class LogBuffer extends ChangeNotifier {
  /// 버퍼를 만든다.
  LogBuffer({this.capacity = 2000});

  /// 최대 보관 건수. 넘으면 오래된 것부터 버린다.
  final int capacity;

  final List<LogRecord> _records = <LogRecord>[];

  /// 보관 중인 로그(오래된 것 먼저). 읽기 전용.
  List<LogRecord> get records => List.unmodifiable(_records);

  /// 지금까지 나온 태그(처음 나온 순서). 화면 필터에 쓴다.
  List<String> get tags {
    final seen = <String>{};
    for (final r in _records) {
      seen.add(r.tag);
    }
    return seen.toList();
  }

  /// 한 건 추가한다.
  void add(LogRecord record) {
    _records.add(record);
    if (_records.length > capacity) {
      _records.removeRange(0, _records.length - capacity);
    }
    notifyListeners();
  }

  /// 전부 지운다.
  void clear() {
    _records.clear();
    notifyListeners();
  }
}
