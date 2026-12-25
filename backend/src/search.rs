//! Search of titles and music. Finds words by how they start, and forgives typos.
//!
//! The database gives the candidates: those with the words, and those with some three letters in
//! common. How alike they are is measured here.
use crate::{
    db::{list, Db},
    scanner::parser::match_key,
};
use std::collections::{BTreeSet, HashMap};

/// From this likeness on, something without the words is still a result.
const ALIKE: f32 = 0.6;

pub struct Table {
    /// Of the rows; `_words` and `_grams` are added to it.
    name: &'static str,
    id: &'static str,
    /// Lower case and without accents.
    key: &'static str,
    /// Importance of each column of `_words`.
    weights: &'static str,
}

pub const TITLES: Table = Table {
    name: "titles",
    id: "id",
    key: "sort_title",
    weights: "1.0, 0.4, 0.2, 0.1",
};
pub const ARTISTS: Table = Table {
    name: "artists",
    id: "id",
    key: "sort_name",
    weights: "1.0",
};
pub const ALBUMS: Table = Table {
    name: "albums",
    id: "id",
    key: "sort_title",
    weights: "1.0, 0.2",
};
pub const TRACKS: Table = Table {
    name: "tracks",
    id: "file_id",
    key: "sort_title",
    weights: "1.0, 0.2",
};

/// A text as a single term of a full-text query.
pub fn quoted(text: &str) -> String {
    format!("\"{}\"", text.replace('"', "\"\""))
}

/// `star wa` -> `"star"* "wa"*`: the words that start like these, in any order.
fn prefixes(words: &[&str]) -> String {
    words
        .iter()
        .map(|w| quoted(w) + "*")
        .collect::<Vec<_>>()
        .join(" ")
}

/// Every three letters of each word, in order. The start weighs more, as it counts twice.
fn trigrams(text: &str) -> Vec<[char; 3]> {
    text.split_whitespace()
        .flat_map(|w| {
            let padded: Vec<char> = "  ".chars().chain(w.chars()).chain([' ']).collect();
            padded
                .windows(3)
                .map(|t| [t[0], t[1], t[2]])
                .collect::<Vec<_>>()
        })
        .collect()
}

/// How much `query` looks like some part of `text`, from 0 to 1.
fn likeness(query: &BTreeSet<[char; 3]>, text: &str) -> f32 {
    let text = trigrams(text);
    let mut best = 0f32;
    for start in 0..text.len() {
        if !query.contains(&text[start]) {
            continue;
        }
        let (mut seen, mut common) = (BTreeSet::new(), 0);
        for t in &text[start..] {
            if seen.insert(t) && query.contains(t) {
                common += 1;
                let all = query.len() + seen.len() - common;
                best = best.max(common as f32 / all as f32);
            }
        }
    }
    best
}

/// Ids of the best results for a text, the best one first.
pub async fn find(db: &Db, table: &Table, text: &str, limit: usize) -> sqlx::Result<Vec<i64>> {
    let Table {
        name,
        id,
        key,
        weights,
    } = table;
    let text = match_key(text);
    let words: Vec<&str> = text
        .split_whitespace()
        .filter(|w| w.chars().any(char::is_alphanumeric))
        .collect();
    if words.is_empty() {
        return Ok(vec![]);
    }
    let query: BTreeSet<[char; 3]> = trigrams(&text).into_iter().collect();
    // The ones with two spaces are only the first letter: too common to look for.
    let grams = query
        .iter()
        .filter(|t| t[1] != ' ')
        .map(|t| quoted(&t.iter().collect::<String>()))
        .collect::<Vec<_>>()
        .join(" OR ");
    let with_words = format!(
        "SELECT t.{id}, t.{key} FROM {name}_words JOIN {name} t ON t.{id} = {name}_words.rowid
         WHERE {name}_words MATCH $1 ORDER BY bm25({name}_words, {weights}) LIMIT 1000"
    );
    let alike = format!(
        "SELECT t.{id}, t.{key} FROM {name}_grams JOIN {name} t ON t.{id} = {name}_grams.rowid
         WHERE {name}_grams MATCH $1 ORDER BY {name}_grams.rank LIMIT 500"
    );
    let (found, alike) = tokio::try_join!(
        sqlx::query_as::<_, (i64, String)>(&with_words)
            .bind(prefixes(&words))
            .fetch_all(db),
        sqlx::query_as::<_, (i64, String)>(&alike)
            .bind(grams)
            .fetch_all(db),
    )?;
    let mut results: HashMap<i64, (f32, String)> = HashMap::new();
    for (id, key) in found {
        let in_name = words
            .iter()
            .all(|w| key.split_whitespace().any(|k| k.starts_with(w)));
        let score = likeness(&query, &key) + if in_name { 0.6 } else { 0.1 };
        results.insert(id, (score, key));
    }
    for (id, key) in alike {
        let score = likeness(&query, &key);
        if score >= ALIKE {
            results.entry(id).or_insert((score, key));
        }
    }
    let mut results: Vec<(i64, (f32, String))> = results.into_iter().collect();
    results.sort_by(|(a, (x, k)), (b, (y, l))| y.total_cmp(x).then_with(|| (k, a).cmp(&(l, b))));
    results.truncate(limit);
    Ok(results.into_iter().map(|r| r.0).collect())
}

/// Rows of `select`, which ends with its tables, in the order of `ids`.
pub async fn rows(
    db: &Db,
    select: &str,
    id: &str,
    ids: &[i64],
) -> sqlx::Result<Vec<serde_json::Value>> {
    sqlx::query(&format!(
        "SELECT {select} JOIN json_each($1) o ON o.value = {id} ORDER BY o.key"
    ))
    .bind(list(ids))
    .try_map(crate::db::object)
    .fetch_all(db)
    .await
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn measures_how_alike_they_are() {
        let like = |q: &str, t: &str| likeness(&trigrams(q).into_iter().collect(), t);
        // The values that PostgreSQL's word_similarity gives.
        assert_eq!(like("word", "two words"), 0.8);
        assert_eq!(like("queen", "queen"), 1.0);
        assert_eq!(like("queen", "bohemian queen live"), 1.0);
        assert!(like("metalica", "metallica") >= ALIKE);
        assert!(like("queen", "king") < ALIKE);
        assert_eq!(like("a", ""), 0.0);
    }

    #[test]
    fn terms_are_only_text() {
        assert_eq!(prefixes(&["star", "wa"]), "\"star\"* \"wa\"*");
        assert_eq!(quoted("a\"b OR *"), "\"a\"\"b OR *\"");
    }
}
