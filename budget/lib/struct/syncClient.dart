import 'dart:async';
import 'package:async/async.dart';
import 'dart:convert';
import 'package:budget/database/binary_string_conversion.dart';
import 'package:budget/database/tables.dart';
import 'package:budget/database/platform/shared.dart';
import 'package:budget/struct/sheetsSyncStorage.dart';
import 'package:budget/functions.dart';
import 'package:budget/struct/databaseGlobal.dart';
import 'package:budget/struct/settings.dart';
import 'package:budget/widgets/accountAndBackup.dart';
import 'package:budget/widgets/navigationFramework.dart';
import 'package:budget/widgets/openBottomSheet.dart';
import 'package:budget/widgets/openPopup.dart';
import 'package:budget/widgets/util/debouncer.dart';
import 'package:budget/widgets/walletEntry.dart';
// import 'package:drift/web.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
// import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:path/path.dart' as p;
import 'package:googleapis/drive/v3.dart' as drive;
import 'package:http/http.dart' as http;
import 'dart:io';

bool isSyncBackupFile(String? backupFileName) {
  if (backupFileName == null) return false;
  return backupFileName.contains("sync-");
}

bool isCurrentDeviceSyncBackupFile(String? backupFileName) {
  if (backupFileName == null) return false;
  return backupFileName == getCurrentDeviceSyncBackupFileName();
}

String getCurrentDeviceSyncBackupFileName({String? clientIDForSync}) {
  if (clientIDForSync == null) clientIDForSync = clientID;
  return "sync-" + clientIDForSync + ".sqlite";
}

String getDeviceFromSyncBackupFileName(String? backupFileName) {
  if (backupFileName == null) return "";
  return (backupFileName).replaceAll("sync-", "").split("-")[0];
}

String getCurrentDeviceName() {
  return (clientID).split("-")[0];
}

Future<DateTime> getDateOfLastSyncedWithClient(String clientIDForSync) async {
  String string =
      sharedPreferences.getString("dateOfLastSyncedWithClient") ?? "{}";
  String lastTimeSynced =
      (jsonDecode(string)[clientIDForSync] ?? "").toString();
  if (lastTimeSynced == "") return DateTime(0);
  try {
    return DateTime.parse(lastTimeSynced);
  } catch (e) {
    print("Error getting time of last sync " + e.toString());
    return DateTime(0);
  }
}

Future<bool> setDateOfLastSyncedWithClient(
    String clientIDForSync, DateTime dateTimeSynced) async {
  String string =
      sharedPreferences.getString("dateOfLastSyncedWithClient") ?? "{}";
  dynamic parsed = jsonDecode(string);
  parsed[clientIDForSync] = dateTimeSynced.toString();
  await sharedPreferences.setString(
      "dateOfLastSyncedWithClient", jsonEncode(parsed));
  return true;
}

// if changeMadeSync show loading and check if syncEveryChange is turned on
Timer? syncTimeoutTimer;
Debouncer backupDebounce = Debouncer(milliseconds: 5000);
Future<void> _saveSheetsSnapshot(SheetsSyncStorage storage) async {
  final snapshot = await getCurrentDBFileInfo();
  await storage.save(getCurrentDeviceSyncBackupFileName(),
      List<int>.from(snapshot.dbFileBytes as Iterable));
}

bool _savingSheetsSnapshot = false;
Timer? _sheetsRetry;
int _sheetsRetrySeconds = 15;

Future<bool> createSyncBackup(
    {bool changeMadeSync = false,
    bool changeMadeSyncWaitForDebounce = true}) async {
  if (appStateSettings["hasSignedIn"] == false) return false;
  final spreadsheet = sheetsSyncSpreadsheet;
  if (spreadsheet.isNotEmpty && changeMadeSync) {
    if (changeMadeSyncWaitForDebounce) {
      backupDebounce.run(() {
        createSyncBackup(
            changeMadeSync: true, changeMadeSyncWaitForDebounce: false);
      });
      return true;
    }
    if (googleUser == null) return false;
    if (_savingSheetsSnapshot || _syncRequestRunning) {
      backupDebounce.run(() {
        createSyncBackup(
            changeMadeSync: true, changeMadeSyncWaitForDebounce: false);
      });
      return false;
    }

    final user = googleUser!;
    _savingSheetsSnapshot = true;
    GoogleAuthClient? client;
    try {
      client = GoogleAuthClient(await user.authHeaders);
      await _saveSheetsSnapshot(SheetsSyncStorage(client, spreadsheet));
      _sheetsRetry?.cancel();
      _sheetsRetrySeconds = 15;
      return true;
    } catch (error) {
      // The local database remains the source for the next attempt.
      debugPrint('Google Sheets backup failed: ${error.runtimeType}');
      final status = error is drive.DetailedApiRequestError ? error.status : null;
      if (error is http.ClientException || error is TimeoutException ||
          status == 429 || (status != null && status >= 500)) {
        _sheetsRetry?.cancel();
        _sheetsRetry = Timer(Duration(seconds: _sheetsRetrySeconds), () {
          if (googleUser != user || sheetsSyncSpreadsheet != spreadsheet) return;
          createSyncBackup(changeMadeSync: true, changeMadeSyncWaitForDebounce: false);
        });
        if (_sheetsRetrySeconds < 120) _sheetsRetrySeconds *= 2;
      }
      return false;
    } finally {
      client?.close();
      _savingSheetsSnapshot = false;
    }
  }
  if (errorSigningInDuringCloud == true) return false;
  if (appStateSettings["backupSync"] == false) return false;
  if (changeMadeSync == true && appStateSettings["syncEveryChange"] == false)
    return false;
  // create the auto syncs after 10 seconds of no changes
  if (changeMadeSync == true &&
      (appStateSettings["syncEveryChange"] == true && kIsWeb) &&
      changeMadeSyncWaitForDebounce == true) {
    print("Running sync debouncer");
    backupDebounce.run(() {
      createSyncBackup(
          changeMadeSync: true, changeMadeSyncWaitForDebounce: false);
    });
  }

  print("Creating sync backup");
  if (changeMadeSync)
    loadingIndeterminateKey.currentState?.setVisibility(true, opacity: 0.4);
  if (syncTimeoutTimer?.isActive == true) {
    // openSnackbar(SnackbarMessage(title: "Please wait..."));
    if (changeMadeSync)
      loadingIndeterminateKey.currentState?.setVisibility(false);
    return false;
  } else {
    syncTimeoutTimer = Timer(Duration(milliseconds: 5000), () {
      syncTimeoutTimer!.cancel();
    });
  }

  bool hasSignedIn = false;
  if (googleUser == null) {
    hasSignedIn = await signInGoogle(
      gMailPermissions: false,
      waitForCompletion: false,
      silentSignIn: true,
    );
  } else {
    hasSignedIn = true;
  }
  if (hasSignedIn == false) {
    if (changeMadeSync)
      loadingIndeterminateKey.currentState?.setVisibility(false);
    return false;
  }

  final authHeaders = await googleUser!.authHeaders;
  final authenticateClient = GoogleAuthClient(authHeaders);
  drive.DriveApi driveApi = drive.DriveApi(authenticateClient);

  drive.FileList fileList = await driveApi.files.list(
      spaces: 'appDataFolder', $fields: 'files(id, name, modifiedTime, size)');
  List<drive.File>? files = fileList.files;

  for (drive.File file in files ?? []) {
    if (isCurrentDeviceSyncBackupFile(file.name)) {
      try {
        await deleteBackup(driveApi, file.id ?? "");
      } catch (e) {
        print(e.toString());
      }
    }
  }
  await createBackup(null,
      silentBackup: true, deleteOldBackups: true, clientIDForSync: clientID);
  if (changeMadeSync)
    loadingIndeterminateKey.currentState?.setVisibility(false);
  return true;
}

class SyncLog {
  SyncLog({
    this.deleteLogType,
    this.updateLogType,
    required this.transactionDateTime,
    required this.pk,
    this.itemToUpdate,
    this.sourceDeleteLog,
  });

  DeleteLogType? deleteLogType;
  UpdateLogType? updateLogType;
  DateTime? transactionDateTime;
  String pk;
  dynamic itemToUpdate;
  final DeleteLog? sourceDeleteLog;

  @override
  String toString() {
    return "SyncLog(deleteLogType: $deleteLogType, updateLogType: $updateLogType, transactionDateTime: $transactionDateTime, pk: $pk, itemToUpdate: $itemToUpdate)";
  }
}

// Only allow one sync at a time
bool canSyncData = true;

bool requestSyncDataCancel = false;

CancelableCompleter<bool> syncDataCompleter = CancelableCompleter(onCancel: () {
  requestSyncDataCancel = true;
});

Future<dynamic> cancelAndPreventSyncOperation() async {
  requestSyncDataCancel = true;
  return await syncDataCompleter.operation.cancel();
}

Future<bool> runForceSignIn(BuildContext context) async {
  if (appStateSettings["forceAutoLogin"] == false) return false;
  if (appStateSettings["hasSignedIn"] == false) return false;
  return await signInGoogle(
    gMailPermissions: false,
    waitForCompletion: false,
    silentSignIn: true,
    context: context,
  );
}

bool _syncRequestRunning = false;

Future<bool> syncData(BuildContext context, {bool downloadOnly = false}) async {
  if (_syncRequestRunning) return false;
  _syncRequestRunning = true;
  // Create a new instance of the completer
  if (syncDataCompleter.isCompleted) {
    syncDataCompleter = CancelableCompleter(onCancel: () {
      requestSyncDataCancel = true;
    });
  }

  syncDataCompleter.complete(_syncData(context, downloadOnly: downloadOnly).whenComplete(() {
    _syncRequestRunning = false;
    requestSyncDataCancel = false;
    canSyncData = true;
    loadingIndeterminateKey.currentState?.setVisibility(false);
  }));
  return syncDataCompleter.operation.value;
}

// load the latest backup and import any newly modified data into the db
Future<bool> _syncData(BuildContext context, {required bool downloadOnly}) async {
  if (canSyncData == false) return false;
  // Syncing data seems to fail on iOS debug mode (at least on iPad).
  // When actually creating the entries, it seems the device disconnects.
  // It works on release though.

  final spreadsheet = sheetsSyncSpreadsheet;
  if (spreadsheet.isEmpty && appStateSettings["backupSync"] == false) return false;
  if (appStateSettings["hasSignedIn"] == false) return false;
  if (spreadsheet.isEmpty && errorSigningInDuringCloud == true) return false;

  // We only want to prevent this if silent sign in, otherwise we can show the user the google login popup every time on web?
  // Prevent sign-in on web - background sign-in cannot access Google Drive etc.
  if (kIsWeb &&
      !entireAppLoaded &&
      appStateSettings["webForceLoginPopupOnLaunch"] != true) return false;

  canSyncData = false;

  bool hasSignedIn = false;
  if (googleUser == null) {
    hasSignedIn = await signInGoogle(
      gMailPermissions: false,
      waitForCompletion: false,
      silentSignIn: true,
    );
  } else {
    hasSignedIn = true;
  }
  if (hasSignedIn == false) {
    canSyncData = true;
    return false;
  }

  final authHeaders = await googleUser!.authHeaders;
  final authenticateClient = GoogleAuthClient(authHeaders);
  try {
    return await _syncWithStorage(context, authenticateClient,
        spreadsheet: spreadsheet, downloadOnly: downloadOnly);
  } finally {
    authenticateClient.close();
  }
}

Future<bool> _syncWithStorage(BuildContext context, GoogleAuthClient authenticateClient,
    {required String spreadsheet, required bool downloadOnly}) async {
  final driveApi = drive.DriveApi(authenticateClient);
  final sheetsStorage = spreadsheet.isEmpty
      ? null
      : SheetsSyncStorage(authenticateClient, spreadsheet);
  List<drive.File> files;
  if (sheetsStorage == null) {
    await createSyncBackup();
    final fileList = await driveApi.files.list(
        spaces: 'appDataFolder', $fields: 'files(id, name, modifiedTime, size)');
    files = fileList.files ?? [];
  } else {
    if (_savingSheetsSnapshot) return false;
    if (!downloadOnly) await _saveSheetsSnapshot(sheetsStorage);
    files = await sheetsStorage.list();
  }

  String checkpoint(drive.File file) => sheetsStorage == null
      ? getDeviceFromSyncBackupFileName(file.name)
      : 'sheets:$spreadsheet:${file.id}';

  List<drive.File> filesToDownloadSyncChanges = [];
  for (drive.File file in files) {
    if (isSyncBackupFile(file.name)) {
      filesToDownloadSyncChanges.add(file);
    }
  }

  print("LOADING SYNC DB");
  DateTime syncStarted = DateTime.now();
  List<SyncLog> syncLogs = [];
  List<drive.File> filesSyncing = [];

  int currentFileIndex = 0;
  loadingProgressKey.currentState?.setProgressPercentage(0);
  for (drive.File file in filesToDownloadSyncChanges) {
    if (requestSyncDataCancel == true) {
      loadingProgressKey.currentState?.setProgressPercentage(0);
      loadingIndeterminateKey.currentState?.setVisibility(false);
      print("Cancelling sync!");
      requestSyncDataCancel = false;
      return false;
    }

    // we don't want to restore this clients backup
    if (isCurrentDeviceSyncBackupFile(file.name)) continue;

    // check if this is a new sync from this specific client
    DateTime lastSynced = await getDateOfLastSyncedWithClient(
        checkpoint(file));

    print("COMPARING TIMES");
    print(file.modifiedTime?.toLocal());
    print(lastSynced);
    if (file.modifiedTime == null ||
        lastSynced.isAfter(file.modifiedTime!.toLocal()) ||
        lastSynced == file.modifiedTime!.toLocal()) {
      print(
          "no need to restore backup from this client, no new backup file to pull data from");
      continue;
    }

    String? fileId = file.id;
    if (fileId == null) continue;
    print("SYNCING WITH " + (file.name ?? ""));
    filesSyncing.add(file);
    loadingIndeterminateKey.currentState?.setVisibility(true);

    final List<int> dataStore;
    if (sheetsStorage != null) {
      dataStore = await sheetsStorage.download(fileId);
    } else {
      final response = await driveApi.files
          .get(fileId, downloadOptions: drive.DownloadOptions.fullMedia) as drive.Media;
      dataStore = [];
      await for (final data in response.stream) {
        dataStore.addAll(data);
      }
    }

    FinanceDatabase databaseSync;

    if (kIsWeb) {
      String dataEncoded = bin2str.encode(Uint8List.fromList(dataStore));

      try {
        databaseSync = await constructDb('syncdb',
            initialDataWeb: Uint8List.fromList(dataStore));
      } catch (e) {
        double megabytes = dataEncoded.length / (1024 * 1024);
        await openPopup(
          context,
          title: "syncing-failed".tr(),
          description: e.toString() +
              "\n\n" +
              megabytes.toString() +
              " MB in size" +
              " when syncing with " +
              file.name.toString(),
          icon: appStateSettings["outlinedIcons"]
              ? Icons.sync_problem_outlined
              : Icons.sync_problem_rounded,
          onSubmit: () {
            popRoute(context);
          },
          onSubmitLabel: "ok".tr(),
        );
        // final html.Storage localStorage = html.window.localStorage;
        // localStorage["moor_db_str_syncdb"] = "";
        throw (e);
      }
    } else {
      final dbFolder = await getApplicationDocumentsDirectory();
      final dbFile = File(p.join(dbFolder.path, 'syncdb.sqlite'));
      await dbFile.writeAsBytes(dataStore);
      databaseSync = await constructDb('syncdb');
    }

    try {
      List<TransactionWallet> newWallets =
          await databaseSync.getAllNewWallets(lastSynced);
      for (TransactionWallet newEntry in newWallets) {
        syncLogs.add(SyncLog(
          deleteLogType: null,
          updateLogType: UpdateLogType.TransactionWallet,
          pk: newEntry.walletPk,
          itemToUpdate: newEntry,
          transactionDateTime: newEntry.dateTimeModified,
        ));
      }
      print("NEW WALLETS");
      if (sheetsStorage == null) print(newWallets);

      List<TransactionCategory> newCategories =
          await databaseSync.getAllNewCategories(lastSynced);
      for (TransactionCategory newEntry in newCategories) {
        syncLogs.add(SyncLog(
          deleteLogType: null,
          updateLogType: UpdateLogType.TransactionCategory,
          pk: newEntry.categoryPk,
          itemToUpdate: newEntry,
          transactionDateTime: newEntry.dateTimeModified,
        ));
      }
      print("NEW CATEGORIES");
      if (sheetsStorage == null) print(newCategories);

      List<Budget> newBudgets = await databaseSync.getAllNewBudgets(lastSynced);
      for (Budget newEntry in newBudgets) {
        syncLogs.add(SyncLog(
          deleteLogType: null,
          updateLogType: UpdateLogType.Budget,
          pk: newEntry.budgetPk,
          itemToUpdate: newEntry,
          transactionDateTime: newEntry.dateTimeModified,
        ));
      }
      print("NEW BUDGETS");
      if (sheetsStorage == null) print(newBudgets);

      List<CategoryBudgetLimit> newCategoryBudgetLimits =
          await databaseSync.getAllNewCategoryBudgetLimits(lastSynced);
      for (CategoryBudgetLimit newEntry in newCategoryBudgetLimits) {
        syncLogs.add(SyncLog(
          deleteLogType: null,
          updateLogType: UpdateLogType.CategoryBudgetLimit,
          pk: newEntry.categoryLimitPk,
          itemToUpdate: newEntry,
          transactionDateTime: newEntry.dateTimeModified,
        ));
      }
      print("NEW CATEGORY LIMITS");
      if (sheetsStorage == null) print(newCategoryBudgetLimits);

      List<Transaction> newTransactions =
          await databaseSync.getAllNewTransactions(lastSynced);
      for (Transaction newEntry in newTransactions) {
        syncLogs.add(SyncLog(
          deleteLogType: null,
          updateLogType: UpdateLogType.Transaction,
          pk: newEntry.transactionPk,
          itemToUpdate: newEntry,
          transactionDateTime: newEntry.dateTimeModified,
        ));
      }
      print("NEW TRANSACTIONS");
      if (sheetsStorage == null) print(newTransactions);

      List<TransactionAssociatedTitle> newTitles =
          await databaseSync.getAllNewAssociatedTitles(lastSynced);
      for (TransactionAssociatedTitle newEntry in newTitles) {
        syncLogs.add(SyncLog(
          deleteLogType: null,
          updateLogType: UpdateLogType.TransactionAssociatedTitle,
          pk: newEntry.associatedTitlePk,
          itemToUpdate: newEntry,
          transactionDateTime: newEntry.dateTimeModified,
        ));
      }
      print("NEW TITLES");
      if (sheetsStorage == null) print(newTitles);

      for (ScannerTemplate newEntry
          in (await databaseSync.getAllNewScannerTemplates(lastSynced))) {
        syncLogs.add(SyncLog(
          deleteLogType: null,
          updateLogType: UpdateLogType.ScannerTemplate,
          pk: newEntry.scannerTemplatePk,
          itemToUpdate: newEntry,
          transactionDateTime: newEntry.dateTimeModified,
        ));
      }

      List<Objective> newObjectives =
          await databaseSync.getAllNewObjectives(lastSynced);
      for (Objective newEntry in newObjectives) {
        syncLogs.add(SyncLog(
          deleteLogType: null,
          updateLogType: UpdateLogType.Objective,
          pk: newEntry.objectivePk,
          itemToUpdate: newEntry,
          transactionDateTime: newEntry.dateTimeModified,
        ));
      }
      print("NEW OBJECTIVES");
      print(newObjectives);

      List<DeleteLog> deleteLogs =
          await databaseSync.getAllNewDeleteLogs(lastSynced);

      for (DeleteLog deleteLog in deleteLogs) {
        syncLogs.add(SyncLog(
          deleteLogType: deleteLog.type,
          sourceDeleteLog: deleteLog,
          updateLogType: null,
          pk: deleteLog.entryPk,
          transactionDateTime: deleteLog.dateTimeModified,
        ));
      }

      print("DELETE LOGS");
      if (sheetsStorage == null) print(deleteLogs);
    } catch (e) {
      print("Syncing error and failed: " + e.toString());
      filesSyncing.remove(file);
      await databaseSync.close();
      loadingProgressKey.currentState?.setProgressPercentage(1);
      canSyncData = true;
      await openPopup(
        context,
        title: "syncing-failed".tr(),
        description: "sync-fail-reason".tr() + "\n\n" + file.name.toString(),
        descriptionWidget: Padding(
          padding: const EdgeInsetsDirectional.only(top: 8, bottom: 12),
          child: CodeBlock(text: e.toString()),
        ),
        icon: appStateSettings["outlinedIcons"]
            ? Icons.sync_problem_outlined
            : Icons.sync_problem_rounded,
        onCancel: () {
          popRoute(context);
        },
        onCancelLabel: "close".tr(),
        onSubmit: () {
          chooseBackup(context, isManaging: true, isClientSync: true);
        },
        onSubmitLabel: "manage".tr(),
      );
      // By returning we do not update the time last synced!
      return false;
    }

    currentFileIndex = currentFileIndex + 1;
    loadingProgressKey.currentState?.setProgressPercentage(
        currentFileIndex / filesToDownloadSyncChanges.length);

    await databaseSync.close();
  }

  if (downloadOnly && filesSyncing.isEmpty) {
    loadingProgressKey.currentState?.setProgressPercentage(1);
    return true;
  }
  await database.processSyncLogs(syncLogs, preserveNewerLocalData: sheetsStorage != null);
  for (drive.File file in filesSyncing)
    await setDateOfLastSyncedWithClient(checkpoint(file),
        file.modifiedTime?.toLocal() ?? DateTime(0));

  try {
    print("UPDATED WALLET CURRENCY");
    await database.getWalletInstance(appStateSettings["selectedWalletPk"]);
  } catch (e) {
    print("Selected wallet not found: " + e.toString());
    await setPrimaryWallet((await database.getAllWallets())[0].walletPk);
  }

  updateSettings(
    "lastSynced",
    syncStarted.toString(),
    pagesNeedingRefresh: [],
    updateGlobalState: getIsFullScreen(context) ? true : false,
  );

  loadingProgressKey.currentState?.setProgressPercentage(0.999);

  Future.delayed(Duration(milliseconds: 300), () {
    loadingProgressKey.currentState?.setProgressPercentage(1);
  });

  canSyncData = true;

  print("DONE SYNCING");
  return true;
}
