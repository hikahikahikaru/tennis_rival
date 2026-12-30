const bool sessionStorageLockAvailable = true;

// 非WebではRecoveryAwareLocalStorage内のキューで同一SDKの操作を直列化する。
Future<bool> withSessionStorageLock(
        String key, Future<void> Function() operation) =>
    operation().then((_) => true);
