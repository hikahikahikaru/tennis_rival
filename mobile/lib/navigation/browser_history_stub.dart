/// Web以外ではブラウザ履歴を操作できないため、呼び出し元へ未対応を返す。
bool restoreBrowserHistoryBy(int delta) => false;

/// Web以外ではURLの正規化は不要。
bool replaceBrowserAuthRoute(String routePath) => false;

/// Web以外ではブラウザの再読み込みは実行できない。
bool reloadBrowserLocation() => false;
