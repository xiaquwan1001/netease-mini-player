//! 歌词域: LRC 与逐字(YRC)歌词.

use super::*;

impl NeteaseProvider {
    pub(super) fn lyric<'a>(&'a self, track: TrackId) -> BoxFuture<'a, ProviderResult<Lyric>> {
        Box::pin(async move {
            let (client, domain, ua, cookie) = self.snapshot();
            // 歌词内容几乎不变, 播放页/滚动/切歌会反复取: 走只读缓存.
            let key = crate::read_cache::cache_key(
                crate::read_cache::endpoint::LYRIC,
                &[("id", track.to_string())],
            );
            let body = self
                .read_cache()
                .get_or_load(crate::read_cache::endpoint::LYRIC, &key, || async {
                    let q = make_query(&cookie, &domain, &ua).param("id", &track.to_string());
                    let resp = client.lyric(&q).await.map_err(map_error)?;
                    check_body(&resp.body)?;
                    Ok(resp.body)
                })
                .await?;
            parse_lyric(&body)
        })
    }

    pub(super) fn word_lyric<'a>(
        &'a self,
        track: TrackId,
    ) -> BoxFuture<'a, ProviderResult<WordLyric>> {
        Box::pin(async move {
            let (client, domain, ua, cookie) = self.snapshot();
            // 同上(逐字歌词 yrc).
            let key = crate::read_cache::cache_key(
                crate::read_cache::endpoint::LYRIC_NEW,
                &[("id", track.to_string())],
            );
            let body = self
                .read_cache()
                .get_or_load(crate::read_cache::endpoint::LYRIC_NEW, &key, || async {
                    let q = make_query(&cookie, &domain, &ua).param("id", &track.to_string());
                    let resp = client.lyric_new(&q).await.map_err(map_error)?;
                    check_body(&resp.body)?;
                    Ok(resp.body)
                })
                .await?;
            parse_word_lyric_body(&body)
        })
    }
}

/// 取 `<section>.lyric` 文本(空串/null 都当没有).
fn section_lyric(body: &Value, section: &str) -> Option<String> {
    body.get(section)
        .and_then(|x| x.get("lyric"))
        .and_then(Value::as_str)
        .filter(|s| !s.is_empty())
        .map(str::to_string)
}

pub(crate) fn parse_lyric(body: &Value) -> ProviderResult<Lyric> {
    Ok(Lyric {
        lrc: section_lyric(body, "lrc"),
        translated: section_lyric(body, "tlyric"),
        romaji: section_lyric(body, "romalrc"),
    })
}

/// 从 lyric_new 响应解析逐字歌词; 无 yrc 时 lines 为空(不报错, 由调用方退化),
/// 但同一 body 里的行级 `lrc`/`tlyric` 一并带回 `line_level` ——
/// 老歌(无逐字)本来就要靠它显示歌词, 不该再去 `/api/song/lyric` 打第二次。
pub(crate) fn parse_word_lyric_body(body: &Value) -> ProviderResult<WordLyric> {
    let lrc = section_lyric(body, "lrc");
    let tlyric = section_lyric(body, "tlyric");
    let line_level = ncm_domain::parse_lrc_with_translation(
        lrc.as_deref().unwrap_or_default(),
        tlyric.as_deref(),
    );
    let Some(yrc) = section_lyric(body, "yrc") else {
        return Ok(WordLyric {
            line_level,
            ..WordLyric::default()
        });
    };
    // ytlrc 实测恒空; 翻译兜底用 tlyric(行级 LRC, 按行首对齐)
    let translated = section_lyric(body, "ytlrc").or(tlyric);
    let mut word_lyric = ncm_domain::parse_word_lyric_with_translation(&yrc, translated.as_deref());
    word_lyric.line_level = line_level;
    Ok(word_lyric)
}
