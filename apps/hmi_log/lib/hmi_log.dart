/// HMI 앱 공통 로그.
///
/// ```dart
/// void main() => runWithHmiLog(() => runApp(const App()), tag: 'lfc');
/// HmiLog.w('lfc', 'startContainer blocked — rosbridge disconnected');
/// showHmiLogSheet(context); // 화면 로그 창
/// ```
library;

export 'src/hmi_log.dart';
export 'src/log_buffer.dart';
export 'src/log_fields.dart';
export 'src/log_record.dart';
export 'src/log_sheet.dart';
export 'src/log_sheet_style.dart';
export 'src/rolling_file_logger.dart';
