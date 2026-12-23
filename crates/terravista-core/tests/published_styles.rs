use std::collections::BTreeMap;

use jung_core::geometry::Point;
use jung_core::line::{LineParams, render_line};
use jung_core::polygon::fill_polygon;
use jung_core::renderer::{BBox, PixelBuffer};
use jung_mvt::{MvtFeature, MvtGeometry, MvtLayer, MvtPolygon, MvtValue, encode_tile};
use jung_style::Color;
use terravista_core::camera::TileCoord;
use terravista_core::camera::{Camera, Viewport};
use terravista_core::location::Coordinate;
use terravista_core::mvt::decode_tile;
use terravista_core::renderer::{
    RenderCommand, RenderFeature, RenderGeometry, TilePlacement, style_document_commands,
};
use terravista_core::style::parse_style_document;

const PROTOMAPS_LIGHT: &str = include_str!("fixtures/protomaps-light-style.json");
const OPENFREEMAP_DARK: &str = include_str!("fixtures/openfreemap-dark-style.json");

const SIZE: u32 = 100;

fn feature(geometry: MvtGeometry, properties: &[(&str, &str)]) -> MvtFeature {
    MvtFeature {
        id: None,
        geometry,
        properties: properties
            .iter()
            .map(|(name, value)| (name.to_string(), MvtValue::String(value.to_string())))
            .collect::<BTreeMap<_, _>>(),
    }
}

fn rectangle(left: f64, right: f64) -> MvtGeometry {
    MvtGeometry::Polygon(vec![MvtPolygon {
        exterior: vec![
            [left, 0.0],
            [right, 0.0],
            [right, 100.0],
            [left, 100.0],
            [left, 0.0],
        ],
        holes: Vec::new(),
    }])
}

fn vertical_line(x: f64) -> MvtGeometry {
    MvtGeometry::LineString(vec![vec![[x, 0.0], [x, 100.0]]])
}

fn layer(name: &str, features: Vec<MvtFeature>) -> MvtLayer {
    MvtLayer {
        name: name.to_string(),
        extent: 4096,
        features,
    }
}

fn paint(commands: &[RenderCommand]) -> PixelBuffer {
    let mut buffer = PixelBuffer::new(SIZE, SIZE);
    // the commands are in pixels with y down, and jung maps y up
    let bbox = BBox {
        min_x: 0.0,
        max_x: f64::from(SIZE),
        min_y: f64::from(SIZE),
        max_y: 0.0,
    };
    let points = |ring: &[[f32; 2]]| -> Vec<Point> {
        ring.iter()
            .map(|[x, y]| Point {
                x: f64::from(*x),
                y: f64::from(*y),
            })
            .collect()
    };
    let color = |channels: [f32; 4]| {
        let [r, g, b, a] = channels.map(|channel| (channel * 255.0).round() as u8);
        Color::rgba(r, g, b, a)
    };
    for command in commands {
        let RenderCommand::DrawVectorLayer { features, .. } = command else {
            panic!("a style draws vector layers only");
        };
        for RenderFeature {
            geometry,
            fill_color,
            stroke_color,
            stroke_width,
        } in features
        {
            match geometry {
                RenderGeometry::Polygon { exterior, holes } => {
                    let holes: Vec<Vec<Point>> = holes.iter().map(|hole| points(hole)).collect();
                    let fill = color(fill_color.unwrap());
                    fill_polygon(&mut buffer, &points(exterior), &holes, &bbox, fill);
                }
                RenderGeometry::Line { points: line } => {
                    let params = LineParams {
                        color: color(stroke_color.unwrap()),
                        width: *stroke_width,
                        ..Default::default()
                    };
                    render_line(&mut buffer, &points(line), &bbox, SIZE, SIZE, &params);
                }
                RenderGeometry::Point { .. } => panic!("neither style has a circle layer"),
            }
        }
    }
    buffer
}

fn render(json: &str, layers: &[MvtLayer], zoom: f64) -> PixelBuffer {
    let style = parse_style_document(json).unwrap();
    let tile = decode_tile(&encode_tile(layers, [0.0, 0.0, 100.0, 100.0])).unwrap();
    let placement = TilePlacement {
        coord: TileCoord::new(14, 8192, 5450),
        screen_x: 0.0,
        screen_y: 0.0,
        size: SIZE as f32,
    };
    let commands = style_document_commands(
        &style,
        &[(&placement, &tile)],
        &Camera::new(Coordinate::new(51.5, -0.1), zoom),
        &Viewport::new(SIZE, SIZE, 1.0),
    );
    paint(&commands)
}

fn color_at_column(buffer: &PixelBuffer, x: u32) -> [u8; 4] {
    let index = ((SIZE / 2 * buffer.width + x) * 4) as usize;
    buffer.data[index..index + 4].try_into().unwrap()
}

#[test]
fn protomaps_light_draws_in_its_own_colors() {
    let layers = [
        // the style paints roads over landuse, whatever the order in the tile
        layer(
            "roads",
            vec![
                feature(vertical_line(85.0), &[("kind", "highway")]),
                feature(vertical_line(25.0), &[("kind", "highway")]),
            ],
        ),
        layer("earth", vec![feature(rectangle(10.0, 100.0), &[])]),
        layer(
            "landuse",
            vec![
                feature(rectangle(20.0, 30.0), &[("kind", "park")]),
                feature(rectangle(30.0, 40.0), &[("kind", "hospital")]),
                feature(rectangle(40.0, 50.0), &[("kind", "unknown to the style")]),
            ],
        ),
        layer(
            "water",
            vec![feature(rectangle(50.0, 60.0), &[("kind", "lake")])],
        ),
        layer(
            "buildings",
            vec![feature(rectangle(60.0, 70.0), &[("kind", "building")])],
        ),
    ];
    let drawn = render(PROTOMAPS_LIGHT, &layers, 16.0);

    let white = [255, 255, 255, 255];
    let earth = [0xe2, 0xdf, 0xda, 255];
    for (column, expected) in [
        (5, [0xcc, 0xcc, 0xcc, 255]),
        (15, earth),
        (21, [0x9c, 0xd3, 0xb4, 255]),
        (25, white),
        (35, [0xe4, 0xda, 0xd9, 255]),
        (45, earth),
        (55, [0x80, 0xde, 0xea, 255]),
        // #cccccc at half opacity over the earth
        (65, [0xd7, 0xd5, 0xd3, 255]),
        (85, white),
        (95, earth),
    ] {
        assert_eq!(color_at_column(&drawn, column), expected, "column {column}");
    }
}

#[test]
fn openfreemap_dark_draws_in_its_own_colors() {
    let layers = [
        layer(
            "water",
            vec![
                feature(rectangle(10.0, 20.0), &[("class", "lake")]),
                feature(rectangle(20.0, 30.0), &[("brunnel", "tunnel")]),
            ],
        ),
        layer(
            "transportation",
            vec![
                feature(vertical_line(50.0), &[("class", "motorway")]),
                feature(vertical_line(80.0), &[("class", "ferry")]),
            ],
        ),
    ];
    let drawn = render(OPENFREEMAP_DARK, &layers, 15.0);

    let background = [12, 12, 12, 255];
    for (column, expected) in [
        (5, background),
        (15, [27, 27, 29, 255]),
        (25, background),
        (50, [0, 0, 0, 255]),
        (80, background),
    ] {
        assert_eq!(color_at_column(&drawn, column), expected, "column {column}");
    }
}
