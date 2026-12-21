use serde_json::{json, Value};
use std::collections::HashSet;

fn text(value: &Value) -> Option<String> {
    match value {
        Value::String(s) if !s.trim().is_empty() => Some(s.trim().to_owned()),
        Value::Number(n) => Some(n.to_string()),
        _ => None,
    }
}

fn first(row: &Value, keys: &[&str]) -> Option<String> {
    keys.iter().find_map(|key| text(&row[key]))
}

// Accept explicit tag positions, including the common "03/12" notation.
fn tag_number(row: &Value, keys: &[&str]) -> Option<u32> {
    keys.iter().find_map(|key| {
        let value = text(&row[key])?;
        let number = match value.split_once('/') {
            Some((n, total)) if total.trim().parse::<u32>().is_ok() => n.trim(),
            _ => &value,
        };
        number.parse::<u32>().ok().filter(|n| *n > 0)
    })
}

// A direct gateway can bypass the Dart adapter. Validate each alias before
// picking it, so a transient URL cannot become a persistent library key.
fn resource_id(row: &Value, keys: &[&str]) -> Option<String> {
    keys.iter().find_map(|key| {
        let value = &row[key];
        if value
            .as_str()
            .is_some_and(|s| s.chars().any(char::is_control))
        {
            return None;
        }
        text(value).filter(|id| id.len() <= 512 && !id.starts_with("//") && !id.contains("://"))
    })
}

fn artist(row: &Value) -> String {
    let field = row
        .get("artist")
        .filter(|v| !v.is_null())
        .unwrap_or(&row["author"]);
    if let Some(list) = field.as_array() {
        let names: Vec<_> = list
            .iter()
            .filter_map(|v| text(v).or_else(|| text(&v["name"])))
            .collect();
        if !names.is_empty() {
            return names.join(" / ");
        }
    }
    text(field).unwrap_or_else(|| "未知歌手".into())
}

// Search results can explicitly specify units. For type=url the gateway uses
// seconds except for qishui. Never infer a unit from the length of a short clip.
fn duration_ms(row: &Value, server: &str) -> Option<u64> {
    for (key, millis) in [
        ("durationMs", true),
        ("dt", true),
        ("interval", false),
        ("duration", server == "qishui"),
        ("time", server == "qishui"),
    ] {
        if let Some(value) = text(&row[key]).and_then(|v| v.parse::<f64>().ok()) {
            let ms = if millis { value } else { value * 1000.0 };
            if (1.0..=86400000.0).contains(&ms) {
                return Some(ms.round() as u64);
            }
        }
    }
    None
}

pub fn normalize(args: &Value) -> Option<Value> {
    if args["server"].as_str().is_none() {
        if args["op"] != "search" {
            return None;
        }
        let raw = &args["data"];
        let rows = raw.get("data").unwrap_or(raw).as_array()?;
        let mut seen = HashSet::new();
        let mut tracks = Vec::new();
        for row in rows {
            let Some(server) = row
                .get("source")
                .or_else(|| row.get("server"))
                .and_then(|value| value.as_str())
            else {
                continue;
            };
            if !matches!(server, "netease" | "tencent" | "qishui" | "kugou") {
                continue;
            }
            let Some(Value::Array(normalized)) = normalize(&json!({
                "server": server,
                "op": "search",
                "data": [row]
            })) else {
                continue;
            };
            for mut track in normalized {
                let Some(id) = track["id"].as_str() else {
                    continue;
                };
                if seen.insert(format!("{server}:{id}")) {
                    track["source"] = Value::String(server.to_owned());
                    tracks.push(track);
                }
            }
            if tracks.len() >= 100 {
                break;
            }
        }
        return Some(Value::Array(tracks));
    }
    let server = args["server"].as_str()?;
    if !matches!(server, "netease" | "tencent" | "qishui" | "kugou") {
        return None;
    }
    let raw = &args["data"];
    let data = raw.get("data").unwrap_or(raw);
    if args["op"] == "url" {
        return Some(json!({"url": text(&data["url"])?, "durationMs": duration_ms(data, server)}));
    }
    let rows = data.as_array()?;
    let mut seen = HashSet::new();
    let tracks: Vec<_> = rows
        .iter()
        .filter_map(|row| {
            let id = resource_id(row, &["id", "songId", "mid", "hash"])?;
            let name = first(row, &["name", "title"])?;
            if !seen.insert(id.clone()) {
                return None;
            }
            Some(json!({
                "id": id, "title": name, "artist": artist(row),
                "album": first(row, &["album", "album_name"]).unwrap_or_default(),
                "trackNumber": tag_number(row, &["trackNumber", "track_number", "track"]),
                "discNumber": tag_number(row, &["discNumber", "disc_number", "disc", "disk"]),
                "durationMs": duration_ms(row, server),
                "artworkId": resource_id(row, &["artworkId", "pic_id"]),
                "lyricId": resource_id(row, &["lyricId", "lyric_id"])
            }))
        })
        .take(100)
        .collect();
    if !rows.is_empty() && tracks.is_empty() {
        return None;
    }
    Some(Value::Array(tracks))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn retains_track_and_disc_without_inventing_missing_numbers() {
        let rows = normalize(&json!({"server":"tencent", "data":[
            {"id":1, "name":"A", "trackNumber":"03/12", "disc":2},
            {"id":2, "name":"B", "track":-1, "disc_number":0},
            {"id":3, "name":"C", "track_number":"9/error", "discNumber":1.5}
        ]}))
        .unwrap();
        assert_eq!(rows[0]["trackNumber"], 3);
        assert_eq!(rows[0]["discNumber"], 2);
        for i in [1, 2] {
            assert!(rows[i]["trackNumber"].is_null());
            assert!(rows[i]["discNumber"].is_null());
        }
    }

    #[test]
    fn preserves_order_normalizes_and_removes_duplicates() {
        let result = normalize(&json!({"server":"netease", "data":[
            {}, {"id": 5, "name": " 歌 ", "artist":[{"name":"A"}, "B"], "dt":4500, "pic_id":"art-5", "lyric_id":"lrc-5"},
            {"id":"5", "title":"重复"}, {"mid":"cc", "title":"下一首", "author":"C"}
        ]}))
        .unwrap();
        assert_eq!(result.as_array().unwrap().len(), 2);
        assert_eq!(result[0]["artist"], "A / B");
        assert_eq!(result[0]["durationMs"], 4500);
        assert_eq!(result[1]["id"], "cc");
        assert_eq!(result[0]["artworkId"], "art-5");
        assert_eq!(result[0]["lyricId"], "lrc-5");
    }

    #[test]
    fn stable_ids_only_with_alias_fallback_and_byte_limits() {
        let limit = format!("{}ab", "歌".repeat(170));
        let too_long = "歌".repeat(171);
        let result = normalize(&json!({"server":"kugou", "data":[
            {"id":"https://media.example/temp", "name":"bad"},
            {"songId":"//media.example/temp", "name":"bad"},
            {"mid":"x\n", "name":"bad"},
            {"hash":too_long, "name":"bad"},
            {
                "id":"file:///tmp/audio", "songId":"\tx", "mid":too_long,
                "hash":" valid ", "name":"ok", "artworkId":"//media.example/temp",
                "pic_id":22, "lyricId":"x\u{85}y", "lyric_id":limit
            },
            {"id":"valid", "name":"duplicate"},
            {"id":limit, "name":"ok", "artworkId":too_long, "lyricId":" https://media.example/lrc "}
        ]}))
        .unwrap();
        assert_eq!(result.as_array().unwrap().len(), 2);
        assert_eq!(result[0]["id"], "valid");
        assert_eq!(result[0]["artworkId"], "22");
        assert_eq!(result[0]["lyricId"], limit);
        assert_eq!(result[1]["id"], limit);
        assert!(result[1]["artworkId"].is_null());
        assert!(result[1]["lyricId"].is_null());
    }

    #[test]
    fn short_clip_units_and_invalid_sources() {
        for server in ["netease", "tencent", "kugou", "qishui"] {
            let duration = if server == "qishui" { 7500.0 } else { 7.5 };
            let v = normalize(&json!({"server":server,"op":"url", "data":{"url":"https://media.example/example", "duration":duration}})).unwrap();
            assert_eq!(v["durationMs"], 7500);
        }
        assert!(normalize(&json!({"server":"local", "data":[]})).is_none());
        assert!(normalize(&json!({"server":"netease", "data":{"error":"denied"}})).is_none());
    }
}
