# WeBook 灾难恢复手册

> 给"接手的人或 AI"的入口文档。读完这份，不用问作者也能把这个项目跑起来、发出会员卡、重建后端。
> 阅读顺序：`README.md`（功能与结构）→ `supabase/README.md`（账号/会员/卡密细节）→ 本文件（恢复与运维）。

## 1. 这个项目是什么

- 应用名：**WeBook**（v1.13.0 起；更早叫 Wisebook / 丹青阅读）
- 形态：纯 Flutter，Windows 桌面端 + Android App；安卓包名 `com.danqing.novel_reader`（历史原因，**不要改**）
- 仓库：`https://github.com/eionlux/novel_reader`（**私有**，需要账号授权才能 clone）
- 后端：**只有一个 Supabase 项目**，没有自建服务器、没有云函数。登录、会员、卡密全在 Postgres 里。

## 2. 后端的三个公开身份信息

这两个值是"客户端公开值"，本来就随 APK 发出去，放在这里不算泄密；**`service_role` / secret key 绝不在此**。

```
SUPABASE_URL        = https://tntjbysuhpqojkiujppa.supabase.co
SUPABASE_ANON_KEY   = sb_publishable_V26FhKthMt8KyO8bgjuhmg_2igi65ia
```

它们原本在 `supabase/app_config.json`（已被 `.gitignore` 忽略，clone 下来是**没有**这个文件的）。重建构建前必须重新创建：

```json
{ "SUPABASE_URL": "https://tntjbysuhpqojkiujppa.supabase.co",
  "SUPABASE_ANON_KEY": "sb_publishable_V26FhKthMt8KyO8bgjuhmg_2igi65ia" }
```

## 3. 数据库里有什么

`supabase/setup.sql` 全量执行过一次后，库里应该只有这些业务对象：

| 对象 | 作用 |
|---|---|
| `public.app_accounts` | 一个 Auth 用户一行，合并邮箱 / 会员状态 / 到期时间 |
| `public.membership_cards` | 卡密哈希、天数、批次、核销状态（**只存哈希，不存明文**） |
| `public.generate_membership_cards(n, days, batch, valid_until)` | 发卡函数，只授 `service_role`，在 SQL Editor 里跑 |
| `public.redeem_membership_card(code)` | 客户端核销 RPC，行锁串行，防同一码两人用 |
| `public.keepalive` | 一行哑表，只为"防项目被暂停"的每日请求能落到数据库 |

会员规则：`is_member = true` 且 `expires_at` 为将来时间才算有效；`expires_at = null` + `is_member = true` 表示**永久会员**；续期是"到期时间往后加天数"，已过期则从激活当天起算。

## 4. 怎么发卡（这是最常被问的事）

进 Supabase 控制台 → **SQL Editor** → 执行：

```sql
-- 10 张 30 天卡，批次名"30天卡"
select * from public.generate_membership_cards(10, 30, '30天卡');

-- 50 张 365 天卡，并限制最晚激活时间
select * from public.generate_membership_cards(
  50, 365, '年度卡 2026', '2027-01-01 00:00:00+00'
);
```

**结果只显示这一次**，明文卡密必须立刻复制保存；数据库只有哈希，事后无法从表里找回。

查批次库存与核销情况：

```sql
select batch_label, duration_days, valid_until,
       count(*) as total,
       count(*) filter (where redeemed_at is null) as unused,
       count(*) filter (where redeemed_at is not null) as redeemed
from public.membership_cards
group by batch_label, duration_days, valid_until
order by max(created_at) desc;
```

查最近谁激活了：

```sql
select c.batch_label, c.duration_days, c.redeemed_at, u.email
from public.membership_cards c
left join auth.users u on u.id = c.redeemed_by
where c.redeemed_at is not null
order by c.redeemed_at desc;
```

手动停掉某人会员：

```sql
update public.app_accounts
set is_member = false, expires_at = null, membership_source = 'manual'
where user_id = (select id from auth.users where email = '用户邮箱');
```

> `setup.sql` 只需在**空项目**里跑一次，不要反复执行（会重建函数与策略）。

## 5. 免费项目被暂停了怎么办

Supabase Free 计划：**7 天内数据库活动太少 → 项目被暂停**，暂停后所有 API 都不响应，直到手动 Resume。付费计划不会暂停。

恢复：Dashboard → 选组织 → 选被暂停的项目 → **Resume project**。暂停后 1 年内可恢复，数据不丢。

现有的防暂停双保险（2026-11 配置）：

1. **GitHub Action** `.github/workflows/keepalive.yml`：每天 UTC 22:17（北京 06:17）curl 一次 `keepalive` 表，随后提交 `.keepalive/last` 心跳，防止仓库 60 天无活动导致定时工作流被停用。
2. **cron-job.org** 任务：每天一次 `GET /rest/v1/keepalive?select=id&limit=1`，Header `apikey` + `Authorization: Bearer <publishable key>`。

自查是否还活着（任意机器）：

```bash
curl -s -o /dev/null -w '%{http_code}\n' \
  'https://tntjbysuhpqojkiujppa.supabase.co/rest/v1/keepalive?select=id&limit=1' \
  -H 'apikey: sb_publishable_V26FhKthMt8KyO8bgjuhmg_2igi65ia' \
  -H 'Authorization: Bearer sb_publishable_V26FhKthMt8KyO8bgjuhmg_2igi65ia'
# 200 = 正常；404 PGRST205 = 表被删；503 / project paused = 被暂停，去 Resume
```

## 6. 重新构建

```powershell
flutter pub get
flutter analyze
flutter test
flutter build apk --release --split-per-abi --dart-define-from-file=supabase/app_config.json
# 产物：build\app\outputs\flutter-apk\app-arm64-v8a-release.apk
flutter build windows --release --dart-define-from-file=supabase/app_config.json
```

**必须带 `--dart-define-from-file`**，否则构建出的 App 没有 Supabase 配置，登录/会员直接不可用（历史上踩过）。

## 7. 绝对不能提交的东西

- `service_role` / secret key（能绕过 RLS 读写全库）
- Supabase 账号密码、GitHub 账号密码
- 坚果云的应用密码、`AppPaths.nutstoreFile` 里的凭据文件
- 任何明文卡密清单

## 8. 保持不变的历史标识

改名 WeBook 时**故意没动**这些，动了就丢数据：

- 包名 `com.danqing.novel_reader`
- 坚果云云端目录 `Wisebook`（`NutstoreService.defaultRoot`）
- Windows 本地书库 `%USERPROFILE%\Documents\丹青阅读\书库`
- 应用数据 `%APPDATA%\DanQingReader`

## 9. 新接手者能做什么 / 不能做什么

能：读代码、解释卡密流程、重新构建、改 UI、发修复版本；只要拿到仓库权限和上面的两个公开值，就能独立跑通。

不能：登录你的 Supabase 控制台（需要你的账号）、重新发卡（需要 Dashboard 或 `service_role`）、恢复被删的云端书库（那在用户自己的坚果云里，不在 Supabase）。
