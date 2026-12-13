import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/sheetsSyncStorage.dart';
import 'package:budget/struct/syncClient.dart';
import 'package:budget/widgets/accountAndBackup.dart';
import 'package:flutter/material.dart';

class SheetsSyncSettings extends StatefulWidget {
  const SheetsSyncSettings({super.key});

  @override
  State<SheetsSyncSettings> createState() => _SheetsSyncSettingsState();
}

class _SheetsSyncSettingsState extends State<SheetsSyncSettings> {
  bool _busy = false;
  String? _status;

  String _text(String vi, String en) =>
      Localizations.localeOf(context).languageCode == 'vi' ? vi : en;

  Future<void> _configure() async {
    String input = sheetsSyncSpreadsheet;
    final form = GlobalKey<FormState>();
    String parse(String text) {
      final uri = Uri.tryParse(text.trim());
      if (uri?.host == 'docs.google.com' &&
          uri!.pathSegments.length >= 3 &&
          uri.pathSegments[0] == 'spreadsheets' &&
          uri.pathSegments[1] == 'd') {
        return uri.pathSegments[2];
      }
      return text.trim();
    }

    final value = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Google Sheets'),
        content: Form(
          key: form,
          child: TextFormField(
            initialValue: input,
            onChanged: (value) => input = value,
            decoration: InputDecoration(
              labelText: _text('Link hoặc ID bảng riêng tư',
                  'Private spreadsheet URL or ID'),
            ),
            validator: (value) {
              final id = parse(value ?? '');
              if (id.isNotEmpty &&
                  !RegExp(r'^[A-Za-z0-9_-]{20,128}$').hasMatch(id)) {
                return _text('Link hoặc ID không hợp lệ',
                    'Invalid spreadsheet URL or ID');
              }
              return null;
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: Text(_text('Hủy', 'Cancel')),
          ),
          TextButton(
            onPressed: () {
              if (form.currentState!.validate())
                Navigator.pop(dialogContext, parse(input));
            },
            child: Text(_text('Lưu', 'Save')),
          ),
        ],
      ),
    );
    if (value == null || value == sheetsSyncSpreadsheet || !mounted) return;
    await sharedPreferences.setString(sheetsSyncPreference, value);
    if (mounted) setState(() => _status = null);
  }

  Future<void> _sync() async {
    setState(() {
      _busy = true;
      _status = null;
    });
    try {
      if (googleUser == null) {
        if (!await signInGoogle() || !mounted) return;
      }
      final signIn = googleSignIn!;
      final scopes = [sheetsSyncScope];
      final authorized = await signIn.canAccessScopes(scopes) ||
          await signIn.requestScopes(scopes);
      if (!authorized)
        throw StateError('Google Sheets permission was not granted.');
      if (!mounted) return;
      if (!await syncData(context)) {
        throw StateError('Google Sheets synchronization did not finish.');
      }
      if (mounted) {
        setState(() => _status =
            _text('Đã đồng bộ Google Sheets.', 'Synced with Google Sheets.'));
      }
    } catch (error) {
      if (mounted) {
        setState(() => _status = _text(
            'Chưa đồng bộ. Dữ liệu vẫn ở máy này. Kiểm tra quyền bảng và thử lại.',
            'Sync failed. Data is still on this device. Check spreadsheet permissions and retry.'));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final configured = sheetsSyncSpreadsheet.isNotEmpty;
    return Column(
      children: [
        ListTile(
          leading: const Icon(Icons.table_chart_outlined),
          title: const Text('Google Sheets'),
          subtitle: Text(configured
              ? _text('Đã chọn bảng. Đồng bộ cần quyền Google Sheets.',
                  'Spreadsheet selected. Google Sheets access is required.')
              : _text('Chọn bảng riêng tư để đồng bộ các thiết bị.',
                  'Choose a private spreadsheet to sync devices.')),
          onTap: _busy ? null : _configure,
        ),
        if (configured)
          TextButton(
            onPressed: _busy ? null : _sync,
            child: Text(_busy
                ? _text('Đang đồng bộ…', 'Syncing…')
                : _text('Đồng bộ Google Sheets ngay',
                    'Sync with Google Sheets now')),
          ),
        if (_status != null) Text(_status!),
      ],
    );
  }
}
