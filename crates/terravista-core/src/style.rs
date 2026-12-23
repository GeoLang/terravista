//! Mapbox GL style documents, read by [`jung_style`].

use jung_style::{ExprValue, FeatureProperties};
use std::collections::HashMap;

pub use jung_style::Style;

use crate::error::Error;
use crate::mvt::AttributeValue;

pub fn parse_style_document(json: &str) -> Result<Style, Error> {
    let style =
        jung_style::parse_style(json).map_err(|error| Error::StyleParse(error.to_string()))?;
    style
        .only_source()
        .map_err(|error| Error::StyleParse(error.to_string()))?;
    Ok(style)
}

pub(crate) struct TileAttributes<'a>(pub &'a HashMap<String, AttributeValue>);

impl FeatureProperties for TileAttributes<'_> {
    fn property(&self, name: &str) -> Option<ExprValue> {
        self.0.get(name).map(|value| match value {
            AttributeValue::String(text) => ExprValue::String(text.clone()),
            AttributeValue::Number(number) => ExprValue::Number(*number),
            AttributeValue::Integer(number) => ExprValue::Number(*number as f64),
            AttributeValue::Boolean(flag) => ExprValue::Boolean(*flag),
        })
    }
}
