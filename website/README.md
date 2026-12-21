# WeBook 丹青阅读 · 官网

「把时间，还给阅读。」

纯静态站点（HTML + CSS + 原生 JS，无构建步骤、无外部依赖），部署在
`https://webook.cerecin.xyz/`（服务器目录 `/var/www/webook`）。

## 目录结构

```
website/
├── index.html              页面结构与全部文案
├── styles.css              设计系统、布局、阅读器主题与响应式
├── main.js                 全部交互逻辑（原生 JS）
├── favicon.svg             朱砂印章书本图标
├── README.md
└── assets/
    ├── covers/             书籍封面插画（640×960 JPG）
    │   ├── biancheng.jpg       《边城》
    │   ├── qingyaji.jpg        《青崖记》
    │   └── renjiancaomu.jpg    《人间草木》
    └── fonts/              自托管子集化字体（WOFF2）
        ├── serif.woff2         思源宋体（可变字重 200–900）
        ├── sans.woff2          思源黑体（可变字重 100–900）
        └── kai.woff2           霞鹜文楷 GB Lite（常规 400）
```

## 设计要点

- **现代东方编辑美学**：米纸 `#f3eee2`、墨 `#1b1c18`、朱砂 `#b1452c`、松烟绿 `#455d4c`、深松 `#16211c`。
- **章节式叙事**：序 → 壹 书架 → 贰 格式 → 叁 沉浸阅读 → 肆 云笺 → 伍 取卷，右侧章节导轨随滚动定位。
- **首屏**：墨晕 canvas 动效 + 3D 景深层叠（桌面窗口 / 手机 / 浮卡 / 印章），细指针悬停倾斜。
- **可交互内容**：
  - 书架：按「小说 / 散文」筛选、心形收藏。
  - 阅读实验室：内嵌《青崖记》第一、二章，支持 5 套主题、5 种字体、字号 / 行距滑杆、按字数容量分页、
    翻页动画（滑动 / 淡入 / 无）、点击左右翻页、键盘 ← →、进度条跳页、书签、跨章节搜索并跳转。
  - 云笺：自动同步开关与「立即同步」状态演示。
  - 下载区：尝试读取 GitHub Releases 最新版本，失败时优雅回退（不依赖外网也能正常显示）。
- **可访问性与性能**：语义化标签与 ARIA、`prefers-reduced-motion` 降级、无 JS 时 `data-reveal` 内容仍可见
  （`js` 类名由 `<head>` 内联脚本添加）、字体 `font-display: swap` 并按页面用字子集化（约 700 KB 总字体体积）。

## 字体子集化

页面用字变化后（新增文案 / 新书节选），重新生成子集即可：

```python
# 依赖：pip install fonttools brotli
from fontTools import subset
# 收集 index.html + main.js 中出现过的全部字符，再分别执行：
# pyftsubset NotoSerifSC-VF.ttf --text-file=chars.txt --flavor=woff2 --output-file=assets/fonts/serif.woff2 --layout-features=* --no-hinting --desubroutinize
# NotoSansSC-VF.ttf → sans.woff2；LXGWWenKaiGBLite-Regular.ttf → kai.woff2
```

原始字体位于 `novel_reader/assets/fonts/`，许可证见 `novel_reader/assets/licenses/FONT_LICENSES.txt`。

## 本地预览

```powershell
python -m http.server 8765 --bind 127.0.0.1 --directory website
# 打开 http://127.0.0.1:8765/
```

## 部署

将本目录内除 `README.md` 外的全部文件同步到服务器 `/var/www/webook`（nginx 配置见
`/etc/nginx/conf.d/zz-webook.conf`，HTTPS 证书由 acme.sh 的 TLS-ALPN-01 方式签发）。