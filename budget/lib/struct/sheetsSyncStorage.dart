import 'dart:convert';

import 'package:googleapis/drive/v3.dart' as drive;
import 'package:googleapis/sheets/v4.dart' as sheets;
import 'package:http/http.dart' as http;

const sheetsSyncScope = sheets.SheetsApi.spreadsheetsScope;

/// Stores one complete, independently replaceable snapshot per device.
class SheetsSyncStorage {
  SheetsSyncStorage(http.Client client, this.spreadsheetId)
      : _spreadsheets = sheets.SheetsApi(client).spreadsheets;

  final sheets.SpreadsheetsResource _spreadsheets;
  final String spreadsheetId;

  static const _prefix = 'Cashew_sync_';
  static const _chunkSize = 40000;
  static const _maxChunks = 200;

  String _title(String name) =>
      '$_prefix${base64Url.encode(utf8.encode(name)).replaceAll('=', '')}';

  String _name(String title) => utf8.decode(
      base64Url.decode(base64Url.normalize(title.substring(_prefix.length))));

  Future<Set<String>> _titles() async {
    final sheet = await _spreadsheets.get(spreadsheetId,
        $fields: 'sheets(properties(title))');
    return {
      for (final tab in sheet.sheets ?? <sheets.Sheet>[])
        if (tab.properties?.title case final String title) title,
    };
  }

  Future<void> save(String name, List<int> bytes) async {
    final title = _title(name);
    final encoded = base64Encode(bytes);
    final chunks = <String>[
      for (var index = 0; index < encoded.length; index += _chunkSize)
        encoded.substring(
            index,
            index + _chunkSize < encoded.length
                ? index + _chunkSize
                : encoded.length),
    ];
    if (chunks.isEmpty || chunks.length > _maxChunks) {
      throw StateError('Cashew snapshot is outside the supported Sheets size.');
    }
    if (!(await _titles()).contains(title)) {
      try {
        await _spreadsheets.batchUpdate(
          sheets.BatchUpdateSpreadsheetRequest(requests: [
            sheets.Request(
              addSheet: sheets.AddSheetRequest(
                properties: sheets.SheetProperties(
                  title: title,
                  gridProperties: sheets.GridProperties(
                      rowCount: _maxChunks + 1, columnCount: 2),
                ),
              ),
            ),
          ]),
          spreadsheetId,
        );
      } catch (_) {
        // A second tab of the same browser can create the sheet first.
        if (!(await _titles()).contains(title)) rethrow;
      }
    }

    // Write metadata and payload in one request. Shorter snapshots ignore old trailing rows.
    await _spreadsheets.values.update(
      sheets.ValueRange(values: [
        [DateTime.now().toUtc().toIso8601String(), chunks.length],
        for (final chunk in chunks) [chunk],
      ]),
      spreadsheetId,
      "'$title'!A1:B${chunks.length + 1}",
      valueInputOption: 'RAW',
    );
  }

  Future<List<drive.File>> list() async {
    final titles =
        (await _titles()).where((title) => title.startsWith(_prefix)).toList();
    if (titles.isEmpty) return [];
    final headers = await _spreadsheets.values.batchGet(
      spreadsheetId,
      ranges: [for (final title in titles) "'$title'!A1:B1"],
    );
    final snapshots = <drive.File>[];
    final ranges = headers.valueRanges ?? [];
    for (var index = 0; index < ranges.length; index++) {
      final rows = ranges[index].values ?? [];
      if (rows.isEmpty || rows.first.length < 2) continue;
      final time = DateTime.tryParse(rows.first.first.toString());
      if (time == null) continue;
      snapshots.add(drive.File(
        id: titles[index],
        name: _name(titles[index]),
        modifiedTime: time,
      ));
    }
    return snapshots;
  }

  Future<List<int>> download(String title) async {
    final range = await _spreadsheets.values
        .get(spreadsheetId, "'$title'!A1:B${_maxChunks + 1}");
    final rows = range.values ?? [];
    if (rows.isEmpty || rows.first.length < 2) {
      throw const FormatException('Missing Cashew snapshot metadata.');
    }
    final count = int.tryParse(rows.first[1].toString());
    if (count == null ||
        count < 1 ||
        count > _maxChunks ||
        rows.length <= count) {
      throw const FormatException('Incomplete Cashew snapshot.');
    }
    return base64Decode(
        rows.skip(1).take(count).map((row) => row.single as String).join());
  }
}
