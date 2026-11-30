# Wisebook 登录、会员与卡密

Wisebook 使用 Supabase Auth 做邮箱注册和登录。登录后输入会员卡密激活；只有会员有效时，App 才允许连接坚果云、备份书籍和同步阅读进度。书籍正文仍存放在用户自己的坚果云里。

## 一次性初始化

1. 在 Supabase 创建项目。
2. 打开 **SQL Editor → New query**。
3. 把 [`setup.sql`](setup.sql) 全部粘贴进去并执行。
4. 在 **Authentication → Sign In / Providers → Email** 开启邮箱登录；按需要决定是否要求邮箱确认。

脚本会创建两张业务表：

- `app_accounts`：一位 Auth 用户一行，合并邮箱、会员状态和到期时间。
- `membership_cards`：卡密哈希、有效天数和一次性核销状态，不保存明文卡密。

如果旧版 `memberships` 表存在，脚本先迁移有效会员状态，再清理旧版的 `profiles`、`memberships`、`redeem_codes`、`redeem_log`。账号密码仍由 Supabase Auth 管理。

## 生成卡密

在 Supabase **SQL Editor** 执行下面的语句。它生成 10 张 30 天卡，并在结果中显示明文卡密：

```sql
select *
from public.generate_membership_cards(10, 30, '30天卡');
```

结果只显示这一次，请立即复制并保存卡密后再发给用户。数据库只保存哈希，之后无法从表里找回明文卡密。参数依次是卡数、会员天数、批次名称和选填的最晚激活时间，例如：

```sql
select *
from public.generate_membership_cards(
  50,
  365,
  '年度卡 2026',
  '2027-01-01 00:00:00+00'
);
```

卡密由随机数生成，每张卡只能激活一次。客户端调用 `redeem_membership_card()`；数据库用行锁串行核销，避免同一码被两个账号同时使用。有效会员续期时，天数会加在原到期时间后；已过期账号从激活时开始计算。永久会员不能再使用有期限的卡。

查看批次、剩余数量和核销数量：

```sql
select batch_label, duration_days, valid_until,
       count(*) as total,
       count(*) filter (where redeemed_at is null) as unused,
       count(*) filter (where redeemed_at is not null) as redeemed
from public.membership_cards
group by batch_label, duration_days, valid_until
order by max(created_at) desc;
```

查看最近核销记录：

```sql
select c.batch_label, c.duration_days, c.redeemed_at, u.email
from public.membership_cards c
left join auth.users u on u.id = c.redeemed_by
where c.redeemed_at is not null
order by c.redeemed_at desc;
```

## App 发布配置

Project URL 和 anon / publishable key 是**应用发布者一次性配置**，不会让每个 App 用户填写。它们是客户端公开值；严禁把 `service_role` 或 secret key 编进 App。

从 **Project Settings → API Keys** 复制 Project URL 与 anon / publishable key，创建本地文件 `supabase/app_config.json`：

```json
{
  "SUPABASE_URL": "https://你的项目.supabase.co",
  "SUPABASE_ANON_KEY": "你的 anon 或 publishable key"
}
```

构建时传入此文件：

```powershell
flutter run --dart-define-from-file=supabase/app_config.json
flutter build windows --release --dart-define-from-file=supabase/app_config.json
flutter build apk --release --dart-define-from-file=supabase/app_config.json
```

这个本地配置文件已加入 `.gitignore`，终端用户没有配置入口。

## 权限和管理

- `app_accounts` 开启 RLS：用户只能读取自己的会员行，不能自己开通或延长会员。
- `membership_cards` 对 `anon` 和 `authenticated` 完全不可读写；只有安全定义函数可以核销。
- 发卡函数只授予 `service_role` 执行权限，Supabase SQL Editor 项目所有者可直接运行；App 只获得卡密核销 RPC 权限。
- 核销成功后会员状态立即更新；App 设置页提供「激活会员卡」「续期卡密」和「刷新状态」。
- `expires_at = null` 且 `is_member = true` 表示永久会员；停用会员可在 SQL Editor 执行：

```sql
update public.app_accounts
set is_member = false,
    expires_at = null,
    membership_source = 'manual'
where user_id = (select id from auth.users where email = '用户邮箱');
```

## 使用效果

- 没登录或会员无效时，坚果云连接、云端导入、上传、下载、自动同步和阅读进度同步都会被拦截；本地阅读不受影响。
- 会员激活后自动恢复云功能；自动同步默认开启，坚果云目录固定为 `Wisebook`。
