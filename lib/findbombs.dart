/// 找炸彈的盤面辨識。
///
/// 規則跟 MeowDoku 一樣（每排、每列、每個色塊各一隻，八方向都不能相鄰），所以解題與
/// 幫點的規劃直接用 meowdoku.dart 的 [solveMeowdoku]、[planMeowdokuFill]；這裡只負責
/// 把截圖讀成同一種 [MeowdokuBoard]（`cats` 在這裡是「已經挖出來的炸彈怪」）。
///
/// 畫面跟 MeowDoku 幾乎相反，那邊的辨識用不上：
/// - 深色底，格子緊貼著畫、中間沒有白色間隔，只有線；
/// - 色塊交界是約 3dp 的近黑實線，色塊內的格線是 1dp、35% 不透明的深色線；
/// - 限時獎勵的色塊外圍框著一圈黃黑斜紋，挖到那一隻之前都在（2026-12-01 前是色塊裡每一格
///   各框一圈，那時的截圖照樣認得出來）。
///
/// 做法：先找「一大塊粉彩色」定出盤面，再用整欄／整列的平均亮度找格線、定出格數，最後
/// 看每兩格之間是粗線還是細線，把細線連起來的格子併成色塊。
///
/// 純 Dart、不碰 Flutter，方便直接拿像素陣列寫測試。
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'meowdoku.dart';

/// 找炸彈的套件名。前景是它時改用這裡的辨識。
const String kFindBombsPackage = 'com.zinnia.games.findbombs';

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
  final _Grid? cols = _fitGrid(
    List<double>.generate(xs.length, (int i) {
      int sum = 0, n = 0;
      for (int y = ys.start; y <= ys.end; y++) {
        sum += px.lum(xs.start + i, y);
        n++;
      }
      return sum / n;
    }),
    xs.start,
  );
  final _Grid? rows = _fitGrid(
    List<double>.generate(ys.length, (int i) {
      int sum = 0, n = 0;
      for (int x = xs.start; x <= xs.end; x++) {
        sum += px.lum(x, ys.start + i);
        n++;
      }
      return sum / n;
    }),
    ys.start,
  );
  if (cols == null || rows == null) {
    throw const FindBombsReadException(FindBombsReadFailure.gridMismatch);
  }
  if (cols.n != rows.n) {
    throw FindBombsReadException(
      FindBombsReadFailure.gridMismatch,
      found: cols.n,
      expected: rows.n,
    );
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
bool findBombsItemModeOn(
  Uint8List rgba, {
  required int width,
  required int height,
  required int rowBytes,
  required MeowdokuBoard board,
}) {
  final _Pixels px = _Pixels(rgba, rowBytes);
  final double dpr = _estimateDpr(px, board);
  final int y0 = board.bottom + (40 * dpr).round();
  final int y1 = math.min(height - 1, board.bottom + (100 * dpr).round());
  int yellow = 0;
  for (int y = y0; y <= y1; y += 2) {
    for (
      int x = math.max(0, board.left);
      x <= math.min(width - 1, board.right);
      x += 2
    ) {
      if (px.primaryYellow(x, y)) yellow++;
    }
  }
  // 亮起的道具鈕約 90dp 寬，在範圍裡露出 40 幾 dp 高，七成以上是黃的；門檻取 80×40dp
  // 的三成。文字或圖示上零星的黃遠不到這個數。
  final double threshold = 0.3 * (80 * dpr / 2) * (40 * dpr / 2);
  return yellow >= threshold;
}

/// 從粗線的寬度推算螢幕密度（每 dp 幾個像素）：遊戲裡色塊交界固定畫 3dp。直的、橫的粗線
/// 都量，取露出最寬的那條——限時獎勵的斜紋會蓋掉貼著它的粗線的一半，取最寬的才是整條。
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
  if (widest < 4) return width / 385;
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
_Grid? _fitGrid(List<double> profile, int offset) {
  final int len = profile.length;
  // 看兩側的距離要比半條粗線遠：粗線 3dp，在 dpr 4 的螢幕上就有 12px，固定 6px 的話
  // 兩側都還落在線上、量不出谷。盤面約 330～390dp 寬，取盤面長度的 0.6%，420dpi 時
  // 剛好是 6。
  final int r = math.max(6, (len * 0.006).round());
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
