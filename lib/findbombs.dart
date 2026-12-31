/// 找炸彈的盤面辨識。
///
/// 規則跟 MeowDoku 一樣（每排、每列、每個色塊各一隻，八方向都不能相鄰），所以解題與
/// 幫點的規劃直接用 meowdoku.dart 的 [solveMeowdoku]、[planMeowdokuFill]；這裡只負責
/// 把截圖讀成同一種 [MeowdokuBoard]（`cats` 在這裡是「已經挖出來的炸彈怪」）。
///
/// 畫面跟 MeowDoku 幾乎相反，那邊的辨識用不上。遊戲的盤面有兩種畫法，兩種都讀：
/// - 2026-12-03 起：每格是一顆凸起的方塊（表面上亮下暗、下緣一條厚度），格子之間是那個顏色
///   自己的深色縫，**色塊之間沒有黑線**，只靠顏色分；已經找到炸彈怪的顏色整塊平貼下去（稍暗、
///   沒有漸層）；盤面底下有一塊深色托盤，往外多 6dp（2026-12-31 起，格子會碰到
///   螢幕兩側返回手勢的手機上是 14dp，格子往內縮讓開）。限時獎勵的斜紋是格子寬的一成，騎在
///   色塊外圍的格線上（貼著盤面邊緣的那段往內收）。
/// - 之前：格子緊貼著畫，色塊交界是約 3dp 的近黑實線，色塊內的格線是 1dp、35% 不透明的深色
///   線；限時獎勵的斜紋鋪在色塊外圍那些格子的內側（2026-12-01 前是每一格各框一圈）。
///
/// 做法：先找「一大塊粉彩色」定出盤面，再用整欄／整列的平均亮度找格線、定出格數。接著看
/// 每兩格之間有沒有黑色粗線：有就是舊畫法，細線連起來的格子併成色塊；一條都沒有就是新畫法，
/// 比相鄰兩格去掉明暗之後的顏色，相同的併成色塊。
///
/// 純 Dart、不碰 Flutter，方便直接拿像素陣列寫測試。
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'meowdoku.dart';

/// 找炸彈的套件名。前景是它時改用這裡的辨識（見 [isFindBombsPackage]）。
const String kFindBombsPackage = 'com.zinnia.games.findbombs';

/// 前景 App 是不是找炸彈：正式的套件名，或後面再多一段的變體（它的除錯版和測試包是
/// `com.zinnia.games.findbombs.test`，畫面跟正式版是同一份程式畫的）。要接著一個點才算，
/// 名字只是開頭一樣的別款 App 不算；問不到前景 App（null）也不算。
bool isFindBombsPackage(String? package) =>
    package == kFindBombsPackage ||
    (package != null && package.startsWith('$kFindBombsPackage.'));

enum FindBombsReadFailure {
  /// 找不到盤面：還沒按「開始」（盤面是灰色的）、上面蓋著彈窗，或不在關卡畫面。
  noGrid,

  /// 找到的格線數對不上：行數與列數不同，或線的間距不平均。
  gridMismatch,

  /// 粗線分出來的色塊數跟盤面邊長不同。
  regionMismatch,

  /// 細線兩邊的格子顏色不同、或粗線兩邊的顏色相同：粗細線有一條讀錯了。
  borderMismatch,
}

class FindBombsReadException implements Exception {
  const FindBombsReadException(this.failure, {this.found, this.expected});

  final FindBombsReadFailure failure;
  final int? found;
  final int? expected;

  @override
  String toString() =>
      'FindBombsReadException($failure, found: $found, '
      'expected: $expected)';
}

/// 從 RGBA 截圖裡找出找炸彈的盤面並讀出色塊與已挖出的炸彈怪。失敗時丟
/// [FindBombsReadException]。
MeowdokuBoard readFindBombsBoard(
  Uint8List rgba, {
  required int width,
  required int height,
  required int rowBytes,
}) {
  final _Pixels px = _Pixels(rgba, rowBytes);

  // ── 1. 盤面範圍：粉彩色像素最多的那一大塊 ──
  final List<int> rowTint = List<int>.generate(height, (int y) {
    int n = 0;
    for (int x = 0; x < width; x += 2) {
      if (px.tint(x, y)) n++;
    }
    return n;
  });
  final _Span? ys = _mainBlock(
    rowTint,
    minPeak: width ~/ 2 * 0.3,
    maxGap: _maxGap(width),
  );
  if (ys == null) {
    throw const FindBombsReadException(FindBombsReadFailure.noGrid);
  }
  final List<int> colTint = List<int>.generate(width, (int x) {
    int n = 0;
    for (int y = ys.start; y <= ys.end; y += 2) {
      if (px.tint(x, y)) n++;
    }
    return n;
  });
  final _Span? xs = _mainBlock(
    colTint,
    minPeak: ys.length / 2 * 0.3,
    maxGap: _maxGap(width),
  );
  if (xs == null) {
    throw const FindBombsReadException(FindBombsReadFailure.noGrid);
  }
  // 盤面大致是正方形；差太多就是別的東西（例如只剩一長條的彈窗按鈕）。
  if (xs.length < 120 || (xs.length - ys.length).abs() > xs.length * 0.15) {
    throw const FindBombsReadException(FindBombsReadFailure.noGrid);
  }

  // ── 2. 格線：整欄（整列）平均亮度比左右兩側都暗的位置 ──
  // 平均量不出來時改成逐點投票再量一次（見 [_valleyVotes]）。
  _Grid? cols =
      _fitGridEither(_profile(px, xs, ys, columns: true), xs.start) ??
      _fitGridByVotes(px, xs, ys, columns: true);
  _Grid? rows =
      _fitGridEither(_profile(px, xs, ys, columns: false), ys.start) ??
      _fitGridByVotes(px, xs, ys, columns: false);
  if (cols == null || rows == null) {
    throw const FindBombsReadException(FindBombsReadFailure.gridMismatch);
  }
  // 兩軸格數不同時，兩軸都把每種量法各量一次，取兩軸都量得到的最大格數（同一個格數取先試的
  // 量法）。盤面是正方形，兩軸格數一定一樣；量錯多半是一軸只對到每隔一條的線、格數變一半：
  // 新畫法的橫線在窄窗口下很淺，作者 Sony 上第 164 關（8×8 開局）的截圖窄窗口只量到 4 條
  // 橫線，「4 格」只靠一條落在它格線之間、深 12.1 的谷擋下（[_kMinDip] 是 12）；截圖暗 5% 或彩度
  // 少一成它就不算谷了，讀成 4 行、8 列
  // （懸浮球自己的截圖就是這樣）。寬窗口量得到全部 7 條。
  if (cols.n != rows.n) {
    final List<_Grid> allCols = _allGridFits(px, xs, ys, columns: true);
    final List<_Grid> allRows = _allGridFits(px, xs, ys, columns: false);
    _Grid? agreedCols, agreedRows;
    for (final _Grid c in allCols) {
      for (final _Grid r in allRows) {
        if (c.n == r.n && (agreedCols == null || c.n > agreedCols.n)) {
          agreedCols = c;
          agreedRows = r;
        }
      }
    }
    if (agreedCols == null || agreedRows == null) {
      throw FindBombsReadException(
        FindBombsReadFailure.gridMismatch,
        found: cols.n,
        expected: rows.n,
      );
    }
    cols = agreedCols;
    rows = agreedRows;
  }
  final int n = rows.n;

  // ── 3. 每兩格之間是粗線（不同色塊）還是細線（同一色塊） ──
  final List<List<bool>> thickRight = <List<bool>>[
    for (int r = 0; r < n; r++)
      <bool>[
        for (int c = 0; c < n - 1; c++)
          _isThick(
            px,
            vertical: true,
            line: cols.line(c + 1),
            from: rows.line(r),
            to: rows.line(r + 1),
            cell: cols.cell,
          ),
      ],
  ];
  final List<List<bool>> thickDown = <List<bool>>[
    for (int r = 0; r < n - 1; r++)
      <bool>[
        for (int c = 0; c < n; c++)
          _isThick(
            px,
            vertical: false,
            line: rows.line(r + 1),
            from: cols.line(c),
            to: cols.line(c + 1),
            cell: rows.cell,
          ),
      ],
  ];

  // 一條粗線都沒有：2026-12-03 起的畫法，色塊之間沒有黑線，改看顏色。
  if (!thickRight.any((List<bool> row) => row.contains(true)) &&
      !thickDown.any((List<bool> row) => row.contains(true))) {
    return _readTiles(px, cols, rows);
  }

  // 細線相連的格子併成同一個色塊，編號照掃描順序給，同一盤每次讀出來都一樣
  // （幫點時要拿來跟解題那次比對）。
  final List<int> parent = List<int>.generate(n * n, (int i) => i);
  int find(int i) {
    while (parent[i] != i) {
      parent[i] = parent[parent[i]];
      i = parent[i];
    }
    return i;
  }

  void join(int a, int b) {
    final int ra = find(a), rb = find(b);
    if (ra != rb) parent[math.max(ra, rb)] = math.min(ra, rb);
  }

  for (int r = 0; r < n; r++) {
    for (int c = 0; c < n; c++) {
      if (c < n - 1 && !thickRight[r][c]) join(r * n + c, r * n + c + 1);
      if (r < n - 1 && !thickDown[r][c]) join(r * n + c, (r + 1) * n + c);
    }
  }
  final Map<int, int> ids = <int, int>{};
  final List<List<int>> regions = <List<int>>[
    for (int r = 0; r < n; r++)
      <int>[
        for (int c = 0; c < n; c++)
          ids.putIfAbsent(find(r * n + c), () => ids.length),
      ],
  ];
  if (ids.length != n) {
    throw FindBombsReadException(
      FindBombsReadFailure.regionMismatch,
      found: ids.length,
      expected: n,
    );
  }

  // ── 4. 顏色：小圖上色用，順便交叉檢查粗細線 ──
  // 色塊數對了不代表分對：漏一條粗線（兩塊併成一塊）又多認一條（一塊拆成兩塊）時數目
  // 不變。每個色塊的底色都不同，所以讀得清楚的兩格之間，細線兩邊要同色、粗線兩邊要
  // 不同色。
  final List<List<int?>> colors = <List<int?>>[
    for (int r = 0; r < n; r++)
      <int?>[
        for (int c = 0; c < n; c++)
          _cellColor(
            px,
            cols.line(c),
            cols.line(c + 1),
            rows.line(r),
            rows.line(r + 1),
          ),
      ],
  ];
  for (int r = 0; r < n; r++) {
    for (int c = 0; c < n; c++) {
      final int? a = colors[r][c];
      if (a == null) continue;
      for (final (int rr, int cc, bool thick) in <(int, int, bool)>[
        if (c < n - 1) (r, c + 1, thickRight[r][c]),
        if (r < n - 1) (r + 1, c, thickDown[r][c]),
      ]) {
        final int? b = colors[rr][cc];
        if (b == null) continue;
        final bool same = _distance(a, b) <= _kSameColorTolerance;
        if (same == thick) {
          throw const FindBombsReadException(
            FindBombsReadFailure.borderMismatch,
          );
        }
      }
    }
  }
  final List<int> regionColors = List<int>.generate(n, (int region) {
    final List<int> seen = <int>[
      for (int r = 0; r < n; r++)
        for (int c = 0; c < n; c++)
          if (regions[r][c] == region && colors[r][c] != null) colors[r][c]!,
    ];
    // 整塊都被炸彈怪、土堆蓋住才會讀不到；給個中性灰，只影響小圖上的顏色。
    return seen.isEmpty ? 0xFF9E9E9E : _majority(seen);
  });

  return MeowdokuBoard(
    regions: regions,
    regionColors: regionColors,
    left: cols.line(0),
    top: rows.line(0),
    right: cols.line(n),
    bottom: rows.line(n),
    rowCenters: <int>[
      for (int r = 0; r < n; r++) (rows.line(r) + rows.line(r + 1)) ~/ 2,
    ],
    colCenters: <int>[
      for (int c = 0; c < n; c++) (cols.line(c) + cols.line(c + 1)) ~/ 2,
    ],
    cats: <List<bool>>[
      for (int r = 0; r < n; r++)
        <bool>[
          for (int c = 0; c < n; c++)
            _hasMonster(
              px,
              cols.line(c),
              cols.line(c + 1),
              rows.line(r),
              rows.line(r + 1),
            ),
        ],
    ],
  );
}

/// 道具模式是不是開著（透視：按了道具鈕、還沒選格子）。這時點盤面會用掉道具而不是
/// 打叉或挖開，幫點的第一下就會把道具浪費掉、那一格也沒挖到。
///
/// 開著時那顆道具鈕會整顆變成主色黃（約 255,212,0），平常道具鈕是深色的。
///
/// 只看盤面下方 40～100dp：道具鈕在 58～113dp，底部導覽列（也有一顆黃色的「目前分頁」）
/// 在 16:9 的螢幕上從 121dp 就開始了（模擬器 1080×1920 量到；20:9 時遠得多）。版面是照
/// dp 排的，所以範圍要用 dp 算、不能用盤面高度的比例——盤面在矮螢幕上會縮小，比例算出來
/// 的範圍就掃進導覽列了。
///
/// 上面的距離都是托盤露出 6dp 時的。露出 14dp 時（[_kWideTrayDp]）格子四邊各縮進 14dp、其他東西
/// 都沒動，所以從盤面下緣算起全部多 14dp，掃描範圍也往下移這麼多。
bool findBombsItemModeOn(
  Uint8List rgba, {
  required int width,
  required int height,
  required int rowBytes,
  required MeowdokuBoard board,
}) {
  final _Pixels px = _Pixels(rgba, rowBytes);
  final double dpr = _estimateDpr(px, board);
  final int? tray = _trayWidth(px, board);
  final double inset = tray != null && _isWideTray(tray, board) ? _kWideTrayDp : 0;
  final int y0 = board.bottom + ((inset + 40) * dpr).round();
  final int y1 = math.min(height - 1, board.bottom + ((inset + 100) * dpr).round());
  int yellow = 0;
  for (int y = y0; y <= y1; y += 2) {
    for (
      int x = math.max(0, board.left);
      x <= math.min(width - 1, board.right);
      x += 2
    ) {
      if (px.litButton(x, y)) yellow++;
    }
  }
  // 亮起的道具鈕約 90dp 寬，在範圍裡露出 40 幾 dp 高，七成以上是黃的；門檻取 80×40dp
  // 的三成。文字或圖示上零星的黃遠不到這個數。
  final double threshold = 0.3 * (80 * dpr / 2) * (40 * dpr / 2);
  return yellow >= threshold;
}

/// 從粗線的寬度推算螢幕密度（每 dp 幾個像素）：遊戲裡色塊交界固定畫 3dp。直的、橫的粗線
/// 都量，取露出最寬的那條——限時獎勵的斜紋會蓋掉貼著它的粗線的一半，取最寬的才是整條。
/// 2026-12-03 起的畫法沒有粗線，改量托盤（[_trayWidth]）。
///
/// 每條粗線都貼著獎勵色塊時（極少見），量到的只有一半寬、算出來的密度也只剩一半。所以用
/// 盤面寬度夾住：盤面在模擬器上量到約 280～385dp 寬（560dpi 最窄、20:9 的 420dpi 最寬），
/// 放寬成 250～400dp。量不到粗線也退回用盤面寬度估。
double _estimateDpr(_Pixels px, MeowdokuBoard board) {
  final int n = board.size;
  final double cell = (board.right - board.left) / n;
  int bound(List<int> centers, int i, int first, int last) => i == 0
      ? first
      : i == n
      ? last
      : (centers[i - 1] + centers[i]) ~/ 2;
  int widest = 0;
  for (int a = 0; a < n; a++) {
    for (int b = 0; b < n - 1; b++) {
      // (a, b) 右邊那條直線，與 (b, a) 下面那條橫線。
      if (board.regions[a][b] != board.regions[a][b + 1]) {
        widest = math.max(
          widest,
          _thickWidth(
            px,
            vertical: true,
            line: bound(board.colCenters, b + 1, board.left, board.right),
            from: bound(board.rowCenters, a, board.top, board.bottom),
            to: bound(board.rowCenters, a + 1, board.top, board.bottom),
            cell: cell,
          ),
        );
      }
      if (board.regions[b][a] != board.regions[b + 1][a]) {
        widest = math.max(
          widest,
          _thickWidth(
            px,
            vertical: false,
            line: bound(board.rowCenters, b + 1, board.top, board.bottom),
            from: bound(board.colCenters, a, board.left, board.right),
            to: bound(board.colCenters, a + 1, board.left, board.right),
            cell: cell,
          ),
        );
      }
    }
  }
  final double width = (board.right - board.left).toDouble();
  if (widest < 4) {
    // 沒有粗線：2026-12-03 起的畫法，改量盤面底下托盤露出的寬度。
    final int? tray = _trayWidth(px, board);
    if (tray == null) return width / 385;
    final double dp = _isWideTray(tray, board) ? _kWideTrayDp : _kTrayDp;
    return (tray / dp).clamp(width / 400, width / 250);
  }
  // 反鋸齒的邊緣不夠黑、不會算進寬度，補半個像素。
  return ((widest + 0.5) / 3).clamp(width / 400, width / 250);
}

/// 限時獎勵還沒拿到的色塊（外圍框著黃黑斜紋的那些）。通常只有一塊；讀不到斜紋就是
/// 空的（時間到了、已經挖到那一隻，或本來就沒有）。
Set<int> findBombsBonusRegions(
  Uint8List rgba, {
  required int rowBytes,
  required MeowdokuBoard board,
}) {
  final _Pixels px = _Pixels(rgba, rowBytes);
  // 有托盤就是 2026-12-03 起的畫法：斜紋騎在格線上，下面那種看格子內側的找法會把獎勵色塊
  // 下面那排鄰居也算進去（實機截圖讀成三倍多的格子），所以分開找。
  if (_trayWidth(px, board) != null) return _bonusRegionsOnTiles(px, board);
  final int n = board.size;
  final Set<int> regions = <int>{};
  for (int r = 0; r < n; r++) {
    // 格子邊界取相鄰中心的中點；頭尾兩格往外推半格。
    final int y0 = r == 0
        ? board.top
        : (board.rowCenters[r - 1] + board.rowCenters[r]) ~/ 2;
    final int y1 = r == n - 1
        ? board.bottom
        : (board.rowCenters[r] + board.rowCenters[r + 1]) ~/ 2;
    for (int c = 0; c < n; c++) {
      final int x0 = c == 0
          ? board.left
          : (board.colCenters[c - 1] + board.colCenters[c]) ~/ 2;
      final int x1 = c == n - 1
          ? board.right
          : (board.colCenters[c] + board.colCenters[c + 1]) ~/ 2;
      // 只看上緣那條斜紋帶（格子邊往內 3%～11%）：斜紋一半黃一半黑，別的東西在這裡
      // 都不是這種黃（最黃的底色藍通道有 122；雷達框是藍的）。斜紋只框色塊外圍，色塊
      // 最上面那排格子的上緣一定有，所以每個獎勵色塊至少有一格認得出來。
      final int a = y0 + ((y1 - y0) * 0.03).round();
      final int b = y0 + ((y1 - y0) * 0.11).round();
      int yellow = 0, total = 0;
      for (int y = a; y <= b; y++) {
        for (int x = x0 + (x1 - x0) ~/ 5; x <= x1 - (x1 - x0) ~/ 5; x += 2) {
          if (px.primaryYellow(x, y)) yellow++;
          total++;
        }
      }
      if (yellow * 5 >= total) regions.add(board.regions[r][c]);
    }
  }
  return regions;
}

/// 把限時獎勵色塊的格子排到最後挖。
///
/// 挖到那一隻、拿到獎勵時，遊戲會跳出全螢幕的慶祝畫面約 2.8 秒：前 600ms 的點擊不理，
/// 之後點一下會關掉它。照順序點下去的話，下一格的連點兩下會被吃掉、再下一格的第一下
/// 拿去關畫面、第二下變成打叉（模擬器實測：9 格只挖到 7 格）。排到最後就沒有下一格了。
///
/// 不選「先挖它再等畫面自己關掉」：要多等約 3 秒，還得跟著動畫長度調。代價是倒數只剩
/// 幾秒時，等輪到它可能已經超時、拿不到獎勵——幫點一格不到一秒，獎勵的時限是 30 秒起跳，
/// 開局就解的話來得及。
List<({int row, int col})> orderFindBombsFill(
  List<({int row, int col})> cells,
  MeowdokuBoard board,
  Set<int> bonusRegions,
) {
  bool bonus(({int row, int col}) cell) =>
      bonusRegions.contains(board.regions[cell.row][cell.col]);
  return <({int row, int col})>[
    ...cells.where((({int row, int col}) c) => !bonus(c)),
    ...cells.where(bonus),
  ];
}

// ─────────────────────────────── 內部 ───────────────────────────────

class _Pixels {
  _Pixels(this.rgba, this.rowBytes);

  final Uint8List rgba;
  final int rowBytes;

  int _i(int x, int y) => y * rowBytes + x * 4;

  /// 格子的粉彩底色。十二種裡最暗的紫（160,138,223）最小通道仍有 138、最淺的米色
  /// （214,203,185）最小通道 185；開始前的灰蓋板（124,120,132）最大通道不到 150，頁面
  /// 底色與線都更暗。白字與奶油色的字最小通道在 225 以上，排除掉，免得標題框的白邊
  /// 跟盤面接成一塊。盤面下方的說明文字是淡灰（189,184,201），亮度跟底色差不多，靠
  /// 「最亮與最暗通道的差」分開：它差 17，十二種底色裡最灰的米色有 29。截圖如果沒轉回
  /// sRGB、還是 Display P3 的數值，兩者會變成 16 和 25，所以門檻取 21，兩種都各留 4 以上。
  bool tint(int x, int y) {
    final int i = _i(x, y);
    final int r = rgba[i], g = rgba[i + 1], b = rgba[i + 2];
    final int hi = math.max(r, math.max(g, b));
    final int lo = math.min(r, math.min(g, b));
    return hi >= 150 && lo >= 110 && lo < 215 && hi - lo >= 21;
  }

  int lum(int x, int y) {
    final int i = _i(x, y);
    return (rgba[i] * 299 + rgba[i + 1] * 587 + rgba[i + 2] * 114) ~/ 1000;
  }

  /// 粗線、炸彈怪的身體、斜紋的黑條：接近純黑。細線與叉是半透明疊在底色上，最亮的
  /// 通道遠高於此。
  bool nearBlack(int x, int y) {
    final int i = _i(x, y);
    return rgba[i] < _kBlackMax &&
        rgba[i + 1] < _kBlackMax &&
        rgba[i + 2] < _kBlackMax;
  }

  /// 主色黃（限時獎勵的斜紋、亮起的道具鈕），sRGB 是 255,212,0。藍色通道放寬到 100：
  /// 廣色域手機的截圖若沒轉回 sRGB，這個黃會變成 248,214,72（Sony 以 Display P3 模式截到），
  /// 卡 70 的話就認不出斜紋。格子底色裡最黃的藍通道也有 122（P3 下 136），不會被誤認。
  bool primaryYellow(int x, int y) {
    final int i = _i(x, y);
    return rgba[i] >= 230 &&
        rgba[i + 1] >= 180 &&
        rgba[i + 1] <= 235 &&
        rgba[i + 2] <= 100;
  }

  int argb(int x, int y) {
    final int i = _i(x, y);
    return 0xFF000000 | (rgba[i] << 16) | (rgba[i + 1] << 8) | rgba[i + 2];
  }

  /// 亮起的道具鈕。2026-12-03 起道具鈕是立體的，亮起時表面是上淺下深的黃色漸層，最上面
  /// 255,229,102，廣色域截圖沒轉回 sRGB 時是 251,230,122，藍通道過不了 [primaryYellow] 的 100，
  /// 而掃的範圍偏偏是按鈕的上半部（縮放加廣色域的截圖有 5 張因此認不出）。這裡只看盤面下方
  /// 那一段，沒有格子，所以藍通道放寬到 125、綠通道放到 240（sRGB 下最黃的雷 243,226,122 也過得了，
  /// 靠的是這段沒有格子）；斜紋仍用 [primaryYellow]，免得把雷的格子當成斜紋。
  bool litButton(int x, int y) {
    final int i = _i(x, y);
    return rgba[i] >= 230 &&
        rgba[i + 1] >= 180 &&
        rgba[i + 1] <= 240 &&
        rgba[i + 2] <= 125;
  }

  /// 盤面底下的托盤（2026-12-03 起）：56,52,63，最外圈的細亮邊 72,68,78。頁面底色 35,33,40、
  /// 托盤下的陰影更暗，都比它暗；格子的顏色都亮得多。廣色域截圖沒轉回 sRGB 時差不了幾個數。
  bool tray(int x, int y) {
    if (x < 0 || y < 0 || y * rowBytes + x * 4 + 2 >= rgba.length || x * 4 >= rowBytes) {
      return false;
    }
    final int i = _i(x, y);
    final int r = rgba[i], g = rgba[i + 1], b = rgba[i + 2];
    final int hi = math.max(r, math.max(g, b)), lo = math.min(r, math.min(g, b));
    final int l = (r * 299 + g * 587 + b * 114) ~/ 1000;
    return l >= 46 && l <= 84 && hi - lo <= 18;
  }
}

const int _kBlackMax = 70;

/// 同一個色塊內各格取樣的差異是個位數；十二種底色兩兩最接近的（紫 210,166,236 與
/// 粉紫 240,179,238）差 45。放在中間偏低。
const int _kSameColorTolerance = 30;

class _Span {
  const _Span(this.start, this.end);

  final int start;
  final int end;

  int get length => end - start + 1;
}

/// 投影曲線裡最長的一段高值。
///
/// 門檻壓得很低：盤面外只有深色底、不是粉彩色的 UI（白字、灰字、黃色按鈕）幾乎是 0，
/// 盤面內則常有大片不是粉彩色的列——限時獎勵的斜紋沿色塊外圍鋪一成多格寬，斜紋色塊佔滿
/// 最旁邊一整欄時，那一段只剩上下幾格有底色。門檻高的話盤面會被切掉一截。
///
/// 短的缺口（不超過 [maxGap]）要接起來：粗線橫越整個盤面時那幾列會掉到 0，斜紋色塊剛好
/// 是整排時還要再加上斜紋的寬度。即使接不起來、切掉了邊上一截，[_fitGrid] 也不靠這裡的
/// 邊緣定格線，只是盤面範圍小一點。
_Span? _mainBlock(
  List<int> profile, {
  required double minPeak,
  required int maxGap,
}) {
  int peak = 0;
  for (final int v in profile) {
    if (v > peak) peak = v;
  }
  if (peak < minPeak) return null;
  final int threshold = (peak * 0.12).ceil();
  _Span? best;
  int? start;
  int lastHigh = -1;
  for (int i = 0; i <= profile.length; i++) {
    final bool high = i < profile.length && profile[i] >= threshold;
    if (high) {
      if (start != null && i - lastHigh - 1 > maxGap) {
        final _Span s = _Span(start, lastHigh);
        if (best == null || s.length > best.length) best = s;
        start = null;
      }
      start ??= i;
      lastHigh = i;
    }
  }
  if (start != null) {
    final _Span s = _Span(start, lastHigh);
    if (best == null || s.length > best.length) best = s;
  }
  return best;
}

/// [_mainBlock] 容許的缺口：粗線約 3dp，加上整排斜紋時一成多格寬（4×4 的大格子在
/// 高密度螢幕上可達 50px 以上），跟著螢幕寬度放大。盤面上方最近的粉彩色是限時獎勵標題框
/// 裡的小色塊，離盤面約 50px，但它窄、過不了門檻，不會被接進來。
int _maxGap(int screenWidth) => math.max(40, screenWidth ~/ 20);

/// 格線的位置：第 0 條是盤面左（上）緣，第 n 條是右（下）緣。
class _Grid {
  const _Grid(this.n, this.origin, this.step);

  final int n;
  final double origin;
  final double step;

  int line(int k) => (origin + step * k).round();

  double get cell => step;
}

/// 從平均亮度曲線找出等距的格線。
///
/// 每條格線（不論粗細）都貫穿整個盤面，所以那一欄的平均亮度會比左右兩側都低；叉、
/// 斜紋、炸彈怪只佔少數幾格，平均下來不會形成這種窄谷。
///
/// 格數從大往小試，每個格數都在所有谷裡挑兩個當第 1 條和第 n−1 條線，推出間距，中間的
/// 線都要對到谷。間距只看谷，不拿盤面範圍去除：限時獎勵的斜紋色塊佔滿邊上一整排時，
/// 粉彩色的範圍會少掉一成多格，用它來算間距，第一條線就偏到對不上了。盤面範圍只拿來
/// 檢查頭尾大致落在邊緣附近。
///
/// 從大往小，是因為格數的因數也會對到（10×10 的線裡每隔一條就是 5×5 的線）。另外再擋
/// 一次：擬合的線以外還有夠深的谷（對到的谷深度中位數的一半以上），代表真正的格子更細，
/// 這組不收。
_Grid? _fitGrid(List<double> profile, int offset, int r) {
  final int len = profile.length;
  final List<double> dip = List<double>.filled(len, 0);
  for (int i = r; i < len - r; i++) {
    dip[i] = math.min(profile[i - r], profile[i + r]) - profile[i];
  }
  // 谷：夠深的連續一段。同一條粗線會有好幾個點超過門檻，取加權中心，深度取最深那點。
  final List<double> at = <double>[];
  final List<double> depth = <double>[];
  int i = r;
  while (i < len - r) {
    if (dip[i] < _kMinDip) {
      i++;
      continue;
    }
    int j = i;
    double sum = 0, weighted = 0, deepest = 0;
    while (j < len - r && dip[j] >= _kMinDip) {
      sum += dip[j];
      weighted += dip[j] * j;
      deepest = math.max(deepest, dip[j]);
      j++;
    }
    at.add(weighted / sum);
    depth.add(deepest);
    i = j;
  }

  int? nearest(double want, double tolerance) {
    int? hit;
    for (int v = 0; v < at.length; v++) {
      if ((at[v] - want).abs() <= tolerance &&
          (hit == null || (at[v] - want).abs() < (at[hit] - want).abs())) {
        hit = v;
      }
    }
    return hit;
  }

  for (int n = kFindBombsMaxSize; n >= kFindBombsMinSize; n--) {
    List<int>? best;
    double bestResidual = double.infinity;
    for (int first = 0; first < at.length; first++) {
      for (int last = first + 1; last < at.length; last++) {
        final double step = (at[last] - at[first]) / (n - 2);
        final double origin = at[first] - step;
        final double end = origin + step * n;
        // 粉彩色的範圍從外框內側才開始（比邊緣內縮半條粗線），斜紋佔滿邊排時再少一成多
        // 格，所以真正的邊緣可以在範圍外面一點，不會在裡面太多。
        if (origin < -step * 0.35 || origin > step * 0.2) continue;
        if (end < len - 1 - step * 0.2 || end > len - 1 + step * 0.35) continue;
        final double tolerance = math.max(3, step * 0.08);
        final List<int> matched = <int>[first];
        double residual = 0;
        for (int k = 2; k < n - 1; k++) {
          final int? hit = nearest(origin + step * k, tolerance);
          if (hit == null) break;
          matched.add(hit);
          residual += (at[hit] - (origin + step * k)).abs();
        }
        if (matched.length != n - 2) continue;
        matched.add(last);
        if (residual < bestResidual) {
          best = matched;
          bestResidual = residual;
        }
      }
    }
    if (best == null) continue;
    // 用對到的內部線重新擬合起點與間距（最小平方）。
    double sx = 0, sy = 0, sxx = 0, sxy = 0;
    for (int k = 1; k < n; k++) {
      final double y = at[best[k - 1]];
      sx += k;
      sy += y;
      sxx += k * k;
      sxy += k * y;
    }
    final int m = n - 1;
    final double fitStep = (m * sxy - sx * sy) / (m * sxx - sx * sx);
    final double fitOrigin = (sy - fitStep * sx) / m;
    // 擬合的線以外不能再有夠深的谷（對到的谷深度中位數的一半以上）。有的話代表真正的
    // 格子更細、只是有一條線沒量到
    // （大塊斜紋把它蓋掉了），這組是用每隔兩、三條的線湊出來的。只查正中間不夠：每隔
    // 三條湊出來的格子，正中間是真格的中心，不會有谷。實機截圖上，正確格線以外夠深的谷
    // 一個都沒有（雷達框、叉、炸彈怪造成的谷都落在格線的容許範圍內）。
    final List<double> depths = <double>[for (final int v in best) depth[v]]
      ..sort();
    final double typical = depths[depths.length ~/ 2];
    final double tolerance = math.max(3, fitStep * 0.08);
    bool stray = false;
    for (int v = 0; v < at.length && !stray; v++) {
      final double k = ((at[v] - fitOrigin) / fitStep).roundToDouble();
      final double off = (at[v] - (fitOrigin + fitStep * k)).abs();
      stray = off > tolerance && depth[v] >= typical * 0.5;
    }
    if (stray) continue;
    return _Grid(n, offset + fitOrigin, fitStep);
  }
  return null;
}

/// 盤面範圍裡每一欄（[columns]）或每一列的平均亮度。
List<double> _profile(_Pixels px, _Span xs, _Span ys, {required bool columns}) {
  final _Span along = columns ? xs : ys, across = columns ? ys : xs;
  return List<double>.generate(along.length, (int i) {
    int sum = 0;
    for (int j = across.start; j <= across.end; j++) {
      sum += columns ? px.lum(along.start + i, j) : px.lum(j, along.start + i);
    }
    return sum / across.length;
  });
}

/// 平均量不出格線時的退路：每一欄（列）裡有多少點比自己左右（上下）[r] 遠的兩點都暗
/// [_kVoteDarker] 以上，多到少換成 0～255（全部都是 0），讓 [_fitGrid] 照樣找谷。
///
/// 2026-12-03 加的：新畫法的白叉外圍有一圈深色邊，同一排裡大半的格子都打了叉時，叉的深色邊落在
/// 同樣的高度，平均下來在格子中間多出谷；經過平貼格子的橫線又比較淡，叉造成的谷就超過典型谷深的
/// 一半，被當成真格子更細、數不出格數（作者在 Sony 上第 154 關玩到一半時遇到）。只打叉、不平貼的
/// 話平均量得出來。格線的縫貫穿整欄，叉的深色邊只佔叉的那幾點：Sony 那張（蓋著錯誤卡片的那角不算）
/// 格線的票七成到九成多，叉、炸彈怪造成的谷一成左右；v4_l53_crossed 窄窗口時經過平貼格子的橫線只
/// 有三到七成，但雜谷最多一成多，照樣分得開。試過中位數：一列裡顏色有好幾種時，中位數落在兩種顏色的
/// 交界，叉的面積稍微變一點它就跳，反而多出更多谷。
List<double> _valleyVotes(
  _Pixels px,
  _Span xs,
  _Span ys, {
  required bool columns,
  required int r,
}) {
  final _Span along = columns ? xs : ys, across = columns ? ys : xs;
  return List<double>.generate(along.length, (int i) {
    if (i < r || i >= along.length - r) return 255;
    final int at = along.start + i;
    int votes = 0;
    for (int j = across.start; j <= across.end; j++) {
      final int here, before, after;
      if (columns) {
        here = px.lum(at, j);
        before = px.lum(at - r, j);
        after = px.lum(at + r, j);
      } else {
        here = px.lum(j, at);
        before = px.lum(j, at - r);
        after = px.lum(j, at + r);
      }
      if (here < math.min(before, after) - _kVoteDarker) votes++;
    }
    return 255 * (1 - votes / across.length);
  });
}

/// 投票時一點要比兩側暗多少才算。第 154 關的截圖上 6～16 都量得出來，取偏低的一邊：P3
/// 和縮放會讓落差變小。
const int _kVoteDarker = 8;

/// 用 [_valleyVotes] 找格線，跟 [_fitGridEither] 一樣先窄後寬，投票的距離和找谷的窗口用同一個。
_Grid? _fitGridByVotes(
  _Pixels px,
  _Span xs,
  _Span ys, {
  required bool columns,
}) {
  final _Span along = columns ? xs : ys;
  for (final int r in <int>{
    _narrowWindow(along.length),
    _wideWindow(along.length),
  }) {
    final _Grid? grid = _fitGrid(
      _valleyVotes(px, xs, ys, columns: columns, r: r),
      along.start,
      r,
    );
    if (grid != null) return grid;
  }
  return null;
}

/// 先用窄的窗口找格線（舊畫法量出來的），找不到再用寬的。
///
/// 窄的：看兩側的距離要比半條粗線遠，粗線 3dp，在 dpr 4 的螢幕上就有 12px，固定 6px 的話
/// 兩側都還落在線上、量不出谷。盤面約 330～390dp 寬，取盤面長度的 0.6%，420dpi 時剛好是 6。
///
/// 寬的（盤面長度的 1/40）：2026-12-03 起的方塊，橫的格線不只一條縫，上面還連著方塊下緣的
/// 厚度（格子的 6%），平貼的方塊下面又有一段陰影，整段暗的有格子的一成多。窄的窗口兩側都還
/// 落在暗的裡面，落差只剩十幾，4×4 這種大格子和整片平貼的盤面就量不出來。1/40 在 12×12
/// 時也只有三成格寬，兩側都落在格子裡。舊畫法照樣先用窄的，結果跟以前一模一樣。
_Grid? _fitGridEither(List<double> profile, int offset) =>
    _fitGrid(profile, offset, _narrowWindow(profile.length)) ??
    _fitGrid(profile, offset, _wideWindow(profile.length));

/// 一軸用每種量法各找一次格線，照試的順序：平均亮度（窄、寬窗口）、逐點投票（窄、寬）。
/// 量不到的不列。兩軸格數對不上時用（見 [readFindBombsBoard]）。
List<_Grid> _allGridFits(
  _Pixels px,
  _Span xs,
  _Span ys, {
  required bool columns,
}) {
  final _Span along = columns ? xs : ys;
  final Set<int> windows = <int>{
    _narrowWindow(along.length),
    _wideWindow(along.length),
  };
  final List<double> mean = _profile(px, xs, ys, columns: columns);
  final List<_Grid> found = <_Grid>[];
  for (final int r in windows) {
    final _Grid? grid = _fitGrid(mean, along.start, r);
    if (grid != null) found.add(grid);
  }
  for (final int r in windows) {
    final _Grid? grid = _fitGrid(
      _valleyVotes(px, xs, ys, columns: columns, r: r),
      along.start,
      r,
    );
    if (grid != null) found.add(grid);
  }
  return found;
}

int _narrowWindow(int length) => math.max(6, (length * 0.006).round());

int _wideWindow(int length) => math.max(6, length ~/ 40);

/// 細線在最暗的底色上也有約 45 的落差；斜紋與叉平均下來不到一半。
const double _kMinDip = 12;

const int kFindBombsMinSize = 4;
const int kFindBombsMaxSize = 12;

/// 兩格交界是不是粗線（見 [_thickWidth]）。
bool _isThick(
  _Pixels px, {
  required bool vertical,
  required int line,
  required int from,
  required int to,
  required double cell,
}) =>
    _thickWidth(
      px,
      vertical: vertical,
      line: line,
      from: from,
      to: to,
      cell: cell,
    ) >=
    _kThickMinRun;

/// 兩格交界上露出來的粗線有幾個像素寬；細線是 0。
///
/// 沿交界取中段（避開兩端的交叉點），對交界兩側一小段窗口裡的每個偏移位置，各算「整段
/// 有多少比例是近黑」。粗線露出來的部分在每個位置都是黑的（比例接近 1）；細線是半透明
/// 疊在底色上，不夠黑（0）；限時獎勵斜紋的黑條是斜的，任何一個固定位置都只有約一半是
/// 黑的。連續幾個位置的比例夠高，就是粗線露出的寬度。
///
/// 不看「交界正中央是不是黑的」：斜紋會蓋掉粗線在它那一側的一半，露出的黑從正中央往
/// 旁邊偏一兩格才開始；格線位置差一個像素，正中央就落在斜紋上了。
int _thickWidth(
  _Pixels px, {
  required bool vertical,
  required int line,
  required int from,
  required int to,
  required double cell,
}) {
  final int span = to - from;
  final int a = from + (span * 0.2).round();
  final int b = to - (span * 0.2).round();
  final int half = math.max(5, (cell * 0.08).round());
  final List<int> black = List<int>.filled(2 * half + 1, 0);
  int total = 0;
  for (int t = a; t <= b; t += 2) {
    total++;
    for (int d = -half; d <= half; d++) {
      if (vertical ? px.nearBlack(line + d, t) : px.nearBlack(t, line + d)) {
        black[d + half]++;
      }
    }
  }
  int run = 0, best = 0;
  for (final int count in black) {
    run = count >= total * _kThickRatio ? run + 1 : 0;
    best = math.max(best, run);
  }
  return best;
}

/// 粗線最窄只露出 1dp：限時獎勵的斜紋蓋掉它在那一側的一半（1.5dp），另一側的格子又有
/// 雷達藍框（框的外緣離格子邊 1dp）時。420dpi 量到 2px，低密度螢幕上只剩一兩個像素，
/// 所以 1px 就算。細線在任何底色上都不夠黑（每個位置的比例都是 0），斜紋的黑條在固定
/// 位置上只有約一半，都碰不到門檻。
const int _kThickMinRun = 1;

/// 一個偏移位置要有多少比例是近黑才算粗線的一部分。模擬器 420dpi 的實機截圖量到：粗線
/// 露出的部分每一條都是 1.00；斜紋格之間的細線，最黑的那個位置最高 0.625（2026-12-01 前
/// 每格各框一圈的畫法；現在色塊裡面沒有斜紋，這種細線只會更淡）。取中間偏高。
const double _kThickRatio = 0.85;

/// 一格的底色：取格子十字方向上離中心兩成的四點（叉是斜的、碰不到；限時獎勵的斜紋
/// 只在外圈一成多），只收粉彩色，至少三點一致才算讀得清楚。炸彈怪、土堆蓋住中央時
/// 會讀不到，回 null。
int? _cellColor(_Pixels px, int x0, int x1, int y0, int y1) {
  final int mx = (x0 + x1) ~/ 2, my = (y0 + y1) ~/ 2;
  final int dx = ((x1 - x0) * 0.2).round(), dy = ((y1 - y0) * 0.2).round();
  final List<int> samples = <int>[
    for (final (int x, int y) in <(int, int)>[
      (mx, my - dy),
      (mx, my + dy),
      (mx - dx, my),
      (mx + dx, my),
    ])
      if (px.tint(x, y)) px.argb(x, y),
  ];
  if (samples.length < 3) return null;
  final int best = _majority(samples);
  final int votes = samples
      .where((int s) => _distance(s, best) <= _kSameColorTolerance)
      .length;
  return votes >= 3 ? best : null;
}

/// 這格是不是已經挖出來的炸彈怪：中央五成見方裡「實心黑」的比例——點本身和上下左右
/// 隔一小段的四點都接近純黑。炸彈怪的身體是一大塊黑；土堆的輪廓線也很黑，但只是細線，
/// 只算近黑的話土堆有 11～14%、炸彈怪 29～35%，太接近。透視道具照出來、還沒挖的炸彈怪
/// 畫成半透明，不夠黑——它本來就還要挖，算成「沒有」才對。
bool _hasMonster(_Pixels px, int x0, int x1, int y0, int y1) {
  final int w = x1 - x0, h = y1 - y0;
  final int k = math.max(2, (w * 0.03).round());
  int solid = 0, total = 0;
  for (int y = y0 + h ~/ 4; y <= y1 - h ~/ 4; y += 2) {
    for (int x = x0 + w ~/ 4; x <= x1 - w ~/ 4; x += 2) {
      total++;
      if (px.nearBlack(x, y) &&
          px.nearBlack(x - k, y) &&
          px.nearBlack(x + k, y) &&
          px.nearBlack(x, y - k) &&
          px.nearBlack(x, y + k)) {
        solid++;
      }
    }
  }
  return solid * 100 >= total * _kMonsterSolidPercent;
}

/// 模擬器截圖量到（隔 3px）：炸彈怪 7.2～12.0%，土堆（挖錯的與透視打開的）0～0.2%，
/// 叉 0.4% 以下。
const int _kMonsterSolidPercent = 3;

int _majority(List<int> samples) {
  int best = samples.first, bestVotes = 0;
  for (final int s in samples) {
    final int votes = samples
        .where((int o) => _distance(o, s) <= _kSameColorTolerance)
        .length;
    if (votes > bestVotes) {
      best = s;
      bestVotes = votes;
    }
  }
  return best;
}

int _distance(int a, int b) {
  int d = 0;
  for (int shift = 0; shift <= 16; shift += 8) {
    d += (((a >> shift) & 0xFF) - ((b >> shift) & 0xFF)).abs();
  }
  return d;
}

// ──────────────────── 2026-12-03 起的畫法（凸起的方塊、沒有黑線） ────────────────────

/// 色塊之間沒有黑線，相鄰兩格去掉明暗之後顏色一樣，就是同一個色塊。
MeowdokuBoard _readTiles(_Pixels px, _Grid cols, _Grid rows) {
  final int n = rows.n;
  final List<List<({int shadeless, int raw})?>> tiles =
      <List<({int shadeless, int raw})?>>[
        for (int r = 0; r < n; r++)
          <({int shadeless, int raw})?>[
            for (int c = 0; c < n; c++)
              _tileColor(
                px,
                cols.line(c),
                cols.line(c + 1),
                rows.line(r),
                rows.line(r + 1),
              ),
          ],
      ];
  final List<int> parent = List<int>.generate(n * n, (int i) => i);
  int find(int i) {
    while (parent[i] != i) {
      parent[i] = parent[parent[i]];
      i = parent[i];
    }
    return i;
  }

  void join(int a, int b) {
    final int ra = find(a), rb = find(b);
    if (ra != rb) parent[math.max(ra, rb)] = math.min(ra, rb);
  }

  for (int r = 0; r < n; r++) {
    for (int c = 0; c < n; c++) {
      final ({int shadeless, int raw})? a = tiles[r][c];
      if (a == null) continue;
      for (final (int rr, int cc) in <(int, int)>[
        if (c < n - 1) (r, c + 1),
        if (r < n - 1) (r + 1, c),
      ]) {
        final ({int shadeless, int raw})? b = tiles[rr][cc];
        if (b != null &&
            _distance(a.shadeless, b.shadeless) <= _kSameShadelessTolerance) {
          join(r * n + c, rr * n + cc);
        }
      }
    }
  }
  // 讀不到顏色的格子（見 [_tileColor]，目前的截圖裡沒有）：上下左右的鄰居都讀得到、又都是
  // 同一塊才併進去；鄰居分屬不同色塊就留著，色塊數對不上、報錯停下，不會猜。鄰居裡也有讀不到
  // 的就不併：兩格都只看讀得到的鄰居的話，同一塊的兩格會各自併到不同的色塊，那一塊又還在別處，
  // 色塊數照樣對、分錯了也不報錯（review 用 4×4 量到）。
  for (int r = 0; r < n; r++) {
    for (int c = 0; c < n; c++) {
      if (tiles[r][c] != null) continue;
      final List<(int, int)> neighbours = <(int, int)>[
        for (final (int rr, int cc) in <(int, int)>[
          (r - 1, c),
          (r + 1, c),
          (r, c - 1),
          (r, c + 1),
        ])
          if (rr >= 0 && rr < n && cc >= 0 && cc < n) (rr, cc),
      ];
      if (neighbours.any(((int, int) p) => tiles[p.$1][p.$2] == null)) {
        continue;
      }
      final Set<int> around = <int>{
        for (final (int rr, int cc) in neighbours) find(rr * n + cc),
      };
      if (around.length == 1) join(r * n + c, around.single);
    }
  }
  final Map<int, int> ids = <int, int>{};
  final List<List<int>> regions = <List<int>>[
    for (int r = 0; r < n; r++)
      <int>[
        for (int c = 0; c < n; c++)
          ids.putIfAbsent(find(r * n + c), () => ids.length),
      ],
  ];
  if (ids.length != n) {
    throw FindBombsReadException(
      FindBombsReadFailure.regionMismatch,
      found: ids.length,
      expected: n,
    );
  }
  final List<int> regionColors = List<int>.generate(n, (int region) {
    final List<int> seen = <int>[
      for (int r = 0; r < n; r++)
        for (int c = 0; c < n; c++)
          if (regions[r][c] == region && tiles[r][c] != null) tiles[r][c]!.raw,
    ];
    return seen.isEmpty ? 0xFF9E9E9E : _majority(seen);
  });
  return MeowdokuBoard(
    regions: regions,
    regionColors: regionColors,
    left: cols.line(0),
    top: rows.line(0),
    right: cols.line(n),
    bottom: rows.line(n),
    rowCenters: <int>[
      for (int r = 0; r < n; r++) (rows.line(r) + rows.line(r + 1)) ~/ 2,
    ],
    colCenters: <int>[
      for (int c = 0; c < n; c++) (cols.line(c) + cols.line(c + 1)) ~/ 2,
    ],
    cats: <List<bool>>[
      for (int r = 0; r < n; r++)
        <bool>[
          for (int c = 0; c < n; c++)
            _hasMonster(
              px,
              cols.line(c),
              cols.line(c + 1),
              rows.line(r),
              rows.line(r + 1),
            ),
        ],
    ],
  );
}

/// 一格的顏色：每格下半部的四點——左右各離邊一成二、78% 高，和三成、七成寬、85% 高。
///
/// 凸起的方塊表面上半部有上亮下暗的漸層，要到格子約 65% 高以下才是原色；平貼的方塊（已經
/// 找到炸彈怪的顏色、挖開的格子）整片是原色再暗 4%。所以只取下半部，比較時再用
/// [_shadeless] 把明暗拿掉，凸起和平貼的同一個顏色就一樣。炸彈怪、土堆、叉都在格子中間，
/// 斜紋只在格線兩側各 5%（貼著盤面邊緣的那段往內 10%），這四點都碰不到——第 52 關玩到一半的
/// 截圖（叉、雷達的藍叉、土堆、兩隻炸彈怪）每一格四點都讀得到。只收粉彩色，至少兩點一致才算；
/// 粉彩色的點不到兩點、或兩種顏色各兩點時回 null（讀不到）。
({int shadeless, int raw})? _tileColor(
  _Pixels px,
  int x0,
  int x1,
  int y0,
  int y1,
) {
  final int w = x1 - x0, h = y1 - y0;
  final List<int> raw = <int>[
    for (final (double fx, double fy) in <(double, double)>[
      (0.12, 0.78),
      (0.88, 0.78),
      (0.30, 0.85),
      (0.70, 0.85),
    ])
      if (px.tint(x0 + (w * fx).round(), y0 + (h * fy).round()))
        px.argb(x0 + (w * fx).round(), y0 + (h * fy).round()),
  ];
  if (raw.length < 2) return null;
  int best = 0, bestVotes = 0;
  for (int i = 0; i < raw.length; i++) {
    final int votes = raw
        .where(
          (int o) =>
              _distance(_shadeless(o), _shadeless(raw[i])) <=
              _kSameShadelessTolerance,
        )
        .length;
    if (votes > bestVotes) {
      best = i;
      bestVotes = votes;
    }
  }
  if (bestVotes < 2) return null;
  // 兩種顏色各兩點（平手）也算讀不到，不挑先看到的那個。
  for (int i = 0; i < raw.length; i++) {
    if (_distance(_shadeless(raw[i]), _shadeless(raw[best])) >
            _kSameShadelessTolerance &&
        raw
                .where(
                  (int o) =>
                      _distance(_shadeless(o), _shadeless(raw[i])) <=
                      _kSameShadelessTolerance,
                )
                .length ==
            bestVotes) {
      return null;
    }
  }
  return (shadeless: _shadeless(raw[best]), raw: raw[best]);
}

/// 把顏色放大到最亮的通道是 255：同一個顏色變暗（混進幾乎是黑的底色）之後還是一樣。
int _shadeless(int argb) {
  final int r = (argb >> 16) & 0xFF, g = (argb >> 8) & 0xFF, b = argb & 0xFF;
  final int top = math.max(r, math.max(g, b));
  if (top == 0) return argb;
  int up(int v) => (v * 255 / top).round();
  return 0xFF000000 | (up(r) << 16) | (up(g) << 8) | up(b);
}

/// 去掉明暗之後，同一個色塊凸起和平貼的格子實機量到完全一樣；十二種顏色兩兩最接近的是毒
/// （210,166,236）和星（240,179,238），去掉明暗後差 41；廣色域截圖沒轉回 sRGB 時是太陽和雷，
/// 差 38。取中間偏低。
const int _kSameShadelessTolerance = 20;

/// 托盤露出幾 dp。遊戲只有這兩種：平常 6；2026-12-31 起，格子會碰到螢幕兩側返回手勢的手機上 14
/// （格子往內縮讓開；盤面本來就離邊夠遠的矮螢幕還是 6）。
const double _kTrayDp = 6;
const double _kWideTrayDp = 14;

/// 是不是寬的那種托盤，看它佔盤面寬度的幾成：盤面約 280～390dp 寬，窄的佔 1.5%～2.1%，寬的
/// （那時盤面約 300～390dp）佔 3.6%～4.7%。取中間的 3%。
bool _isWideTray(int tray, MeowdokuBoard board) =>
    tray > (board.right - board.left) * 0.03;

/// 托盤露出幾個像素（[_estimateDpr] 用）：2026-12-03 起盤面底下有一塊深色托盤，比盤面往外多
/// [_kTrayDp] 或 [_kWideTrayDp]，最外圈還有一條細細的亮邊，一起算。從盤面左右兩邊、上中下三個高度往外量，取中位數；
/// 量到的盤面邊緣可能差幾個像素，所以先在 8px 內找托盤的起點。舊畫法沒有托盤，回 null。
int? _trayWidth(_Pixels px, MeowdokuBoard board) {
  final List<int> found = <int>[];
  for (final double f in <double>[0.3, 0.5, 0.7]) {
    final int y = (board.top + (board.bottom - board.top) * f).round();
    for (final (int edge, int step) in <(int, int)>[
      (board.left, -1),
      (board.right, 1),
    ]) {
      int k = 0;
      while (k < 8 && !px.tray(edge + step * k, y)) {
        k++;
      }
      if (k == 8) continue;
      int run = 0;
      while (run < 200 && px.tray(edge + step * (k + run), y)) {
        run++;
      }
      found.add(run);
    }
  }
  if (found.length < 3) return null;
  found.sort();
  final int median = found[found.length ~/ 2];
  return median < 4 ? null : median;
}

/// 2026-12-03 起的斜紋：寬度是格子的一成，騎在色塊外圍的格線上（兩側各一半），貼著盤面
/// 邊緣的那段整條收在盤面裡面。
///
/// 看每個色塊外圍的每一段邊：沿著邊取中間六成，橫跨格線兩側各 4% 的那一條（貼著盤面邊緣的
/// 那段改成往內 2%～8%）。斜紋一半黃一半黑，黃的超過一成五就算有斜紋；黃的不到 3%、又大半是
/// 粉彩色（格子或縫）的算乾淨。外圍有斜紋、而且一段乾淨的都沒有的色塊才是獎勵色塊：旁邊的
/// 色塊跟它相鄰的那幾段也有斜紋，通常別的邊是乾淨的。
///
/// 但被獎勵色塊包住的色塊每一段都跟它共用、全有斜紋；貼著盤面上緣的那段又常常讀不出乾淨
/// （凸起的方塊上緣那條亮邊不是粉彩色，實機截圖約一半），所以三面被包住、靠著上緣的也會符合。
/// 這種色塊排到最後挖的話，它的格子可能排在獎勵那格後面，連點兩下落在慶祝畫面上（review 指出）。
/// 遊戲一次只有一個限時獎勵，符合的不只一個時只留有斜紋的段數最多的：包住別人的那塊，跟被包住的
/// 共用的每一段兩邊都算到，外圍又還有自己的，一定比較多；一樣多就都留著（排到最後，跟以前一樣）。
Set<int> _bonusRegionsOnTiles(_Pixels px, MeowdokuBoard board) {
  final int n = board.size;
  int line(List<int> centers, int i, int first, int last) => i == 0
      ? first
      : i == n
      ? last
      : (centers[i - 1] + centers[i]) ~/ 2;
  final Map<int, int> taped = <int, int>{}, clear = <int, int>{};
  void look(int region, {required bool vertical, required int at, required int from, required int to, required int a, required int b}) {
    int yellow = 0, pastel = 0, total = 0;
    final int span = to - from;
    for (int t = from + (span * 0.2).round(); t <= to - (span * 0.2).round(); t += 2) {
      for (int d = a; d <= b; d++) {
        final int x = vertical ? at + d : t, y = vertical ? t : at + d;
        total++;
        if (px.primaryYellow(x, y)) {
          yellow++;
        } else if (px.tint(x, y)) {
          pastel++;
        }
      }
    }
    if (total == 0) return;
    if (yellow * 100 >= total * 15) {
      taped[region] = (taped[region] ?? 0) + 1;
    } else if (yellow * 100 < total * 3 && pastel * 2 >= total) {
      clear[region] = (clear[region] ?? 0) + 1;
    }
  }

  for (int r = 0; r < n; r++) {
    final int y0 = line(board.rowCenters, r, board.top, board.bottom);
    final int y1 = line(board.rowCenters, r + 1, board.top, board.bottom);
    final int h = y1 - y0, near = (h * 0.04).round();
    for (int c = 0; c < n; c++) {
      final int x0 = line(board.colCenters, c, board.left, board.right);
      final int x1 = line(board.colCenters, c + 1, board.left, board.right);
      final int w = x1 - x0, nearX = (w * 0.04).round();
      final int region = board.regions[r][c];
      // 上、下：橫跨格線各 4%；盤面邊緣那段往內 2%～8%。
      if (r == 0) {
        look(region, vertical: false, at: y0, from: x0, to: x1, a: (h * 0.02).round(), b: (h * 0.08).round());
      } else if (board.regions[r - 1][c] != region) {
        look(region, vertical: false, at: y0, from: x0, to: x1, a: -near, b: near);
      }
      if (r == n - 1) {
        look(region, vertical: false, at: y1, from: x0, to: x1, a: -(h * 0.08).round(), b: -(h * 0.02).round());
      } else if (board.regions[r + 1][c] != region) {
        look(region, vertical: false, at: y1, from: x0, to: x1, a: -near, b: near);
      }
      if (c == 0) {
        look(region, vertical: true, at: x0, from: y0, to: y1, a: (w * 0.02).round(), b: (w * 0.08).round());
      } else if (board.regions[r][c - 1] != region) {
        look(region, vertical: true, at: x0, from: y0, to: y1, a: -nearX, b: nearX);
      }
      if (c == n - 1) {
        look(region, vertical: true, at: x1, from: y0, to: y1, a: -(w * 0.08).round(), b: -(w * 0.02).round());
      } else if (board.regions[r][c + 1] != region) {
        look(region, vertical: true, at: x1, from: y0, to: y1, a: -nearX, b: nearX);
      }
    }
  }
  final Map<int, int> candidates = <int, int>{
    for (final MapEntry<int, int> e in taped.entries)
      if ((clear[e.key] ?? 0) == 0) e.key: e.value,
  };
  if (candidates.isEmpty) return const <int>{};
  final int most = candidates.values.reduce(math.max);
  return <int>{
    for (final MapEntry<int, int> e in candidates.entries)
      if (e.value == most) e.key,
  };
}
