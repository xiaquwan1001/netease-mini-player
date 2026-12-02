//! 登录/身份域命令: login-cookie / login-qr / login-sms / whoami / profile / signin.

use super::{announce, provider, Args, BoxErr};
use ncm_provider::Capability;
use ncm_service::identity::merge_device_cookie;
use ncm_service::Core;
use std::io::Write as _;

pub(crate) async fn login_cookie(core: &mut Core, args: &Args) -> Result<(), BoxErr> {
    let incoming = args
        .positional
        .first()
        .ok_or("usage: ncm login-cookie \"MUSIC_U=...\"")?;
    let cookie = merge_device_cookie(&core.session.cookie, incoming, &core.session.device_id);
    let mut next = core.session.clone();
    next.cookie = cookie;
    core.apply_session(next)?;
    println!("cookie saved -> {}", core.store.path().display());
    println!("logged_in = {}", core.session.is_logged_in());
    Ok(())
}

pub(crate) async fn login_qr(core: &mut Core, _args: &Args) -> Result<(), BoxErr> {
    // 桌面端的官方网页登录通道: 不用 WebView, 也没有 HttpOnly cookie 的读取问题.
    announce(core);
    let p = provider(core, Capability::Login)?;
    let key = p.login_qr_create().await?;
    println!("用手机网易云 App 扫描: {}", key.url);
    println!("(二维码内容同上; 有效期约 {}s, 过期请重跑)", key.expires_in);
    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(210);
    let mut last = String::new();
    loop {
        tokio::time::sleep(std::time::Duration::from_secs(2)).await;
        let outcome = p.login_qr_check(&key.key, None).await?;
        let check = outcome.check;
        let now = format!("{:?}", check.state);
        if now != last {
            println!("状态: {now} (code={})", check.code);
            last = now;
        }
        match check.state {
            ncm_domain::QrLoginState::Confirmed => {
                let cookie = outcome.cookie.ok_or("confirmed 但没有 cookie")?;
                core.apply_login_cookie(&cookie)?;
                println!("登录成功 logged_in = {}", core.session.is_logged_in());
                println!("cookie saved -> {}", core.store.path().display());
                break;
            }
            ncm_domain::QrLoginState::Expired => {
                println!("二维码已过期, 请重跑 ncm login-qr");
                break;
            }
            ncm_domain::QrLoginState::Failed => {
                println!("扫码失败 code={}", check.code);
                break;
            }
            _ => {}
        }
        if std::time::Instant::now() > deadline {
            println!("等待超时, 请重跑 ncm login-qr");
            break;
        }
    }
    Ok(())
}

pub(crate) async fn login_sms(core: &mut Core, args: &Args) -> Result<(), BoxErr> {
    // 手机号+短信验证码: 与扫码同属"网页登录"通道(weapi), 不是 App 原生登录族.
    let phone = args
        .positional
        .first()
        .ok_or("usage: ncm login-sms <手机号> [验证码] [--country 86]")?
        .clone();
    let country = args.value("country").unwrap_or_else(|| "86".to_string());
    announce(core);
    let p = provider(core, Capability::Login)?;
    let code = match args.positional.get(1) {
        Some(c) => c.clone(),
        None => {
            let sent = p.login_sms_send(&phone, &country).await?;
            println!(
                "验证码已发送(code={}, {}s 内有效){}",
                sent.code,
                sent.expires_in,
                if sent.message.is_empty() {
                    String::new()
                } else {
                    format!(": {}", sent.message)
                }
            );
            print!("输入收到的验证码: ");
            std::io::stderr().flush().ok();
            let mut line = String::new();
            std::io::stdin().read_line(&mut line)?;
            line.trim().to_string()
        }
    };
    if code.is_empty() {
        return Err("没有输入验证码".into());
    }
    let outcome = p.login_sms_verify(&phone, &code, &country).await?;
    core.apply_login_cookie(&outcome.cookie)?;
    println!("登录成功 logged_in = {}", core.session.is_logged_in());
    if !outcome.result.nickname.is_empty() {
        println!("昵称: {}", outcome.result.nickname);
    }
    println!("cookie saved -> {}", core.store.path().display());
    Ok(())
}

pub(crate) async fn profile(core: &mut Core, _args: &Args) -> Result<(), BoxErr> {
    let p = provider(core, Capability::ProfileDetail)?;
    announce(core);
    let d = p.profile_detail().await?;
    println!("{}", serde_json::to_string_pretty(&d)?);
    Ok(())
}

pub(crate) async fn signin(core: &mut Core, args: &Args) -> Result<(), BoxErr> {
    // ncm signin          -> 只看状态
    // ncm signin --do     -> 真签到
    announce(core);
    let p = provider(core, Capability::Signin)?;
    let s = if args.has("--do") {
        p.sign_in().await?
    } else {
        p.signin_status().await?
    };
    println!(
        "signed_today = {} point = {}",
        s.signed_today, s.today_point
    );
    println!(
        "total = {} 连续 = {} 本周 = {}",
        s.total_days, s.continuous_days, s.week_days
    );
    for d in &s.recent {
        println!("  {} {}", d.day, if d.signed { "已签" } else { "-" });
    }
    Ok(())
}

pub(crate) fn whoami(core: &Core) -> Result<(), BoxErr> {
    println!("data_dir   = {}", core.store.path().display());
    println!("device_id  = {}", core.session.device_id);
    println!("logged_in  = {}", core.session.is_logged_in());
    match core.session.profile.as_ref() {
        Some(p) => println!("account    = #{} {} vip={}", p.user_id, p.nickname, p.vip),
        None => println!("account    = (尚未同步资料)"),
    }
    println!(
        "cookie_keys= {}",
        core.session
            .cookie
            .split(';')
            .filter_map(|p| p.split_once('=').map(|(k, _)| k.trim()))
            .collect::<Vec<_>>()
            .join(",")
    );
    for p in core.providers.all() {
        println!(
            "provider   = {} ({}) caps={:?}",
            p.id(),
            p.name(),
            p.capabilities()
        );
    }
    Ok(())
}
