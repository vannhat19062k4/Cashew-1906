import 'package:budget/database/tables.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

late String clientID;
late FinanceDatabase database;
late SharedPreferences sharedPreferences;
final uuid = Uuid();

const sheetsSyncPreference = 'googleSheetsSyncSpreadsheet';

String get sheetsSyncSpreadsheet =>
    sharedPreferences.getString(sheetsSyncPreference) ?? '';
