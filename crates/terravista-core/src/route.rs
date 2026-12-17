//! Route engine — on-device turn-by-turn navigation.
//!
//! Provides route geometry display, step-by-step instructions,
//! and progress tracking along a route.

use serde::{Deserialize, Serialize};

use crate::location::Coordinate;

/// A navigation route with geometry and instructions.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Route {
    pub geometry: Vec<Coordinate>,
    pub distance_m: f64,
    pub duration_s: f64,
    pub steps: Vec<RouteStep>,
}

/// A single step/maneuver in a route.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct RouteStep {
    pub instruction: String,
    pub maneuver: Maneuver,
    pub distance_m: f64,
    pub duration_s: f64,
    pub start_index: usize,
    pub end_index: usize,
}

/// Turn-by-turn maneuver type.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum Maneuver {
    Depart,
    TurnLeft,
    TurnRight,
    SlightLeft,
    SlightRight,
    SharpLeft,
    SharpRight,
    UTurn,
    Straight,
    Merge,
    RampLeft,
    RampRight,
    Roundabout,
    Arrive,
}

/// Navigation state — tracks progress along a route.
pub struct Navigator {
    route: Route,
    current_step: usize,
    vertex_distances: Vec<f64>,
    distance_travelled: f64,
    distance_remaining: f64,
    off_route: bool,
    has_joined_route: bool,
}

struct RoutePosition {
    distance_travelled: f64,
    distance_to_route: f64,
}

const OFF_ROUTE_METRES: f64 = 50.0;

impl Navigator {
    /// Create a navigator for a given route.
    pub fn new(route: Route) -> Self {
        let total_dist = route.distance_m;
        let mut vertex_distances = vec![0.0];
        let mut route_length = 0.0;
        for segment in route.geometry.windows(2) {
            route_length += segment[0].distance_to(&segment[1]);
            vertex_distances.push(route_length);
        }
        Self {
            route,
            current_step: 0,
            vertex_distances,
            distance_travelled: 0.0,
            distance_remaining: total_dist,
            off_route: false,
            has_joined_route: false,
        }
    }

    /// Update navigation state with new user location.
    pub fn update(&mut self, location: &Coordinate) -> NavigationUpdate {
        // nothing to follow, and the index maths below would underflow
        if self.route.steps.is_empty() || self.route.geometry.is_empty() {
            self.off_route = true;
            return NavigationUpdate {
                status: NavStatus::OffRoute,
                current_step: 0,
                distance_to_next_step: 0.0,
                distance_remaining: 0.0,
                instruction: "No route".to_string(),
            };
        }

        let route_length = self.vertex_distances[self.route.geometry.len() - 1];
        let position = self.find_position_ahead(location).filter(|position| {
            // a route that loops back ends beside its start, so a first fix there is a departure
            self.has_joined_route
                || route_length - position.distance_travelled > OFF_ROUTE_METRES
                || location.distance_to(&self.route.geometry[0]) <= OFF_ROUTE_METRES
        });
        self.off_route = position.is_none();
        let Some(position) = position else {
            return NavigationUpdate {
                status: NavStatus::OffRoute,
                current_step: self.current_step,
                distance_to_next_step: 0.0,
                distance_remaining: self.distance_remaining,
                instruction: "Recalculating...".to_string(),
            };
        };
        self.has_joined_route = true;
        self.distance_travelled = position.distance_travelled;

        // Update current step based on position
        while self.current_step < self.route.steps.len() - 1 {
            let step = &self.route.steps[self.current_step];
            if self.distance_travelled >= self.vertex_distances[step.end_index] {
                self.current_step += 1;
            } else {
                break;
            }
        }

        self.distance_remaining = route_length - self.distance_travelled;

        let last_step = self.route.steps.len() - 1;
        // routers add an arrive step that starts and ends at the last vertex
        let only_arrival_left = self.current_step == last_step
            || self.vertex_distances[self.route.steps[self.current_step].end_index] == route_length;
        let status = if only_arrival_left
            && position.distance_to_route < 20.0
            && self.distance_remaining < 20.0
        {
            self.current_step = last_step;
            NavStatus::Arrived
        } else {
            NavStatus::OnRoute
        };

        let step = &self.route.steps[self.current_step];
        let dist_to_next =
            (self.vertex_distances[step.end_index] - self.distance_travelled).max(0.0);

        NavigationUpdate {
            status,
            current_step: self.current_step,
            distance_to_next_step: dist_to_next,
            distance_remaining: self.distance_remaining,
            instruction: step.instruction.clone(),
        }
    }

    /// Get current route.
    pub fn route(&self) -> &Route {
        &self.route
    }

    /// Whether user is off-route.
    pub fn is_off_route(&self) -> bool {
        self.off_route
    }

    fn find_position_ahead(&self, location: &Coordinate) -> Option<RoutePosition> {
        // at 1.0, points up to 50 m behind a driver on a straight road cost the same as the right one
        const COST_PER_METRE_AHEAD: f64 = 0.5;
        let cost = |position: &RoutePosition| {
            position.distance_to_route + COST_PER_METRE_AHEAD * position.distance_travelled
        };

        if let [only_vertex] = self.route.geometry.as_slice() {
            let distance_to_route = location.distance_to(only_vertex);
            return (distance_to_route <= OFF_ROUTE_METRES).then_some(RoutePosition {
                distance_travelled: 0.0,
                distance_to_route,
            });
        }

        self.route
            .geometry
            .windows(2)
            .zip(self.vertex_distances.windows(2))
            .filter(|(_, distances)| distances[1] >= self.distance_travelled)
            .map(|(segment, distances)| {
                let length = segment[0].distance_to(&segment[1]);
                let already_travelled = if length > 0.0 {
                    ((self.distance_travelled - distances[0]) / length).clamp(0.0, 1.0)
                } else {
                    0.0
                };
                let (distance_to_route, along) =
                    distance_to_segment(location, &segment[0], &segment[1], already_travelled);
                RoutePosition {
                    distance_travelled: distances[0] + along * length,
                    distance_to_route,
                }
            })
            .filter(|position| position.distance_to_route <= OFF_ROUTE_METRES)
            .min_by(|a, b| cost(a).total_cmp(&cost(b)))
    }
}

/// Result of a navigation update.
#[derive(Debug, Clone)]
pub struct NavigationUpdate {
    pub status: NavStatus,
    pub current_step: usize,
    pub distance_to_next_step: f64,
    pub distance_remaining: f64,
    pub instruction: String,
}

/// Navigation status.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum NavStatus {
    OnRoute,
    OffRoute,
    Arrived,
}

/// Distance in metres from `p` to the part of the segment `a`-`b` past
/// `first_along`, plus how far along the segment the closest point sits (0 at
/// `a`, 1 at `b`).
///
/// Uses a local equirectangular projection, which is accurate over the short
/// spans between route vertices.
fn distance_to_segment(
    p: &Coordinate,
    a: &Coordinate,
    b: &Coordinate,
    first_along: f64,
) -> (f64, f64) {
    const METRES_PER_DEGREE: f64 = 111_320.0;
    let lon_scale = p.latitude.to_radians().cos() * METRES_PER_DEGREE;

    let px = (p.longitude - a.longitude) * lon_scale;
    let py = (p.latitude - a.latitude) * METRES_PER_DEGREE;
    let bx = (b.longitude - a.longitude) * lon_scale;
    let by = (b.latitude - a.latitude) * METRES_PER_DEGREE;

    let len_sq = bx * bx + by * by;
    let along = if len_sq > 0.0 {
        ((px * bx + py * by) / len_sq).clamp(first_along, 1.0)
    } else {
        first_along
    };

    let dx = px - along * bx;
    let dy = py - along * by;
    ((dx * dx + dy * dy).sqrt(), along)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn simple_route() -> Route {
        Route {
            geometry: vec![
                Coordinate::new(51.5, -0.1),
                Coordinate::new(51.501, -0.1),
                Coordinate::new(51.502, -0.1),
                Coordinate::new(51.503, -0.099),
                Coordinate::new(51.504, -0.098),
            ],
            distance_m: 500.0,
            duration_s: 60.0,
            steps: vec![
                RouteStep {
                    instruction: "Head north".to_string(),
                    maneuver: Maneuver::Depart,
                    distance_m: 300.0,
                    duration_s: 36.0,
                    start_index: 0,
                    end_index: 2,
                },
                RouteStep {
                    instruction: "Turn right".to_string(),
                    maneuver: Maneuver::TurnRight,
                    distance_m: 200.0,
                    duration_s: 24.0,
                    start_index: 2,
                    end_index: 4,
                },
            ],
        }
    }

    #[test]
    fn test_navigator_on_route() {
        let mut nav = Navigator::new(simple_route());
        // Within 50m of route point (51.501, -0.1)
        let update = nav.update(&Coordinate::new(51.501, -0.1001));
        assert_eq!(update.status, NavStatus::OnRoute);
        assert_eq!(update.current_step, 0);
    }

    #[test]
    fn test_navigator_off_route() {
        let mut nav = Navigator::new(simple_route());
        // Way off route
        let update = nav.update(&Coordinate::new(52.0, 1.0));
        assert_eq!(update.status, NavStatus::OffRoute);
    }

    #[test]
    fn test_navigator_arrived() {
        let mut nav = Navigator::new(simple_route());
        nav.update(&Coordinate::new(51.5, -0.1));
        // At the end point
        let update = nav.update(&Coordinate::new(51.504, -0.098));
        assert_eq!(update.status, NavStatus::Arrived);
    }
}

#[cfg(test)]
mod regression_tests {
    use super::*;

    fn straight_route() -> Route {
        // two vertices 2 km apart, as a router would emit for a straight road
        Route {
            geometry: vec![
                Coordinate::new(51.5000, -0.1),
                Coordinate::new(51.5180, -0.1),
            ],
            distance_m: 2001.0,
            duration_s: 120.0,
            steps: vec![RouteStep {
                instruction: "Head north".to_string(),
                maneuver: Maneuver::Depart,
                distance_m: 2001.0,
                duration_s: 120.0,
                start_index: 0,
                end_index: 1,
            }],
        }
    }

    /// Standing on the line between two distant vertices is on-route, even
    /// though both vertices are a kilometre away.
    #[test]
    fn test_midpoint_of_long_segment_is_on_route() {
        let mut nav = Navigator::new(straight_route());
        let update = nav.update(&Coordinate::new(51.5090, -0.1));
        assert_eq!(update.status, NavStatus::OnRoute);
        assert!(!nav.is_off_route());
    }

    #[test]
    fn test_arrival_waits_for_the_end_of_a_long_last_segment() {
        let mut nav = Navigator::new(straight_route());

        let past_the_middle = nav.update(&Coordinate::new(51.5091, -0.1));
        assert_eq!(past_the_middle.status, NavStatus::OnRoute);
        assert_metres(past_the_middle.distance_remaining, 989.6);
        assert_metres(past_the_middle.distance_to_next_step, 989.6);

        let at_the_end = nav.update(&Coordinate::new(51.51795, -0.1));
        assert_eq!(at_the_end.status, NavStatus::Arrived);
        assert_metres(at_the_end.distance_remaining, 5.6);
    }

    #[test]
    fn test_arrival_does_not_need_the_exact_last_vertex() {
        let mut route = straight_route();
        route.steps.push(RouteStep {
            instruction: "Arrive".to_string(),
            maneuver: Maneuver::Arrive,
            distance_m: 0.0,
            duration_s: 0.0,
            start_index: 1,
            end_index: 1,
        });
        let mut nav = Navigator::new(route);

        let past_the_middle = nav.update(&Coordinate::new(51.5091, -0.1));
        assert_eq!(past_the_middle.current_step, 0);
        assert_metres(past_the_middle.distance_to_next_step, 989.6);

        let just_before_the_end = nav.update(&Coordinate::new(51.51795, -0.1));
        assert_eq!(just_before_the_end.status, NavStatus::Arrived);
        assert_eq!(just_before_the_end.instruction, "Arrive");
    }

    fn assert_metres(actual: f64, expected: f64) {
        assert!(
            (actual - expected).abs() < 0.1,
            "{actual} m, not {expected}"
        );
    }

    fn route_with_a_step_per_segment(vertices: &[(f64, f64)]) -> Route {
        Route {
            geometry: vertices
                .iter()
                .map(|(latitude, longitude)| Coordinate::new(*latitude, *longitude))
                .collect(),
            distance_m: 0.0,
            duration_s: 0.0,
            steps: (1..vertices.len())
                .map(|end_index| RouteStep {
                    instruction: format!("Step {end_index}"),
                    maneuver: Maneuver::Straight,
                    distance_m: 0.0,
                    duration_s: 0.0,
                    start_index: end_index - 1,
                    end_index,
                })
                .collect(),
        }
    }

    #[test]
    fn test_step_ends_at_its_last_vertex() {
        let mut nav = Navigator::new(route_with_a_step_per_segment(&[
            (51.50, -0.10),
            (51.51, -0.10),
            (51.51, -0.09),
        ]));

        let before_the_turn = nav.update(&Coordinate::new(51.506, -0.1));
        assert_eq!(before_the_turn.current_step, 0);
        assert_metres(before_the_turn.distance_to_next_step, 444.8);
        assert_metres(before_the_turn.distance_remaining, 1136.8);

        let past_the_turn = nav.update(&Coordinate::new(51.51, -0.096));
        assert_eq!(past_the_turn.current_step, 1);
        assert_metres(past_the_turn.distance_to_next_step, 415.2);
    }

    #[test]
    fn test_route_ending_beside_its_start_is_followed_from_the_start() {
        let mut nav = Navigator::new(route_with_a_step_per_segment(&[
            (51.50, -0.1000),
            (51.51, -0.1000),
            (51.51, -0.0998),
            (51.50, -0.0998),
        ]));

        let nearer_the_last_segment = nav.update(&Coordinate::new(51.5001, -0.09985));
        assert_eq!(nearer_the_last_segment.status, NavStatus::OnRoute);
        assert_eq!(nearer_the_last_segment.current_step, 0);
        assert_metres(nearer_the_last_segment.distance_remaining, 2226.6);

        nav.update(&Coordinate::new(51.5099, -0.1));
        let on_the_way_back = nav.update(&Coordinate::new(51.505, -0.0998));
        assert_eq!(on_the_way_back.status, NavStatus::OnRoute);
        assert_eq!(on_the_way_back.current_step, 2);
        assert_metres(on_the_way_back.distance_remaining, 556.0);

        let at_the_end = nav.update(&Coordinate::new(51.50005, -0.0998));
        assert_eq!(at_the_end.status, NavStatus::Arrived);
    }

    #[test]
    fn test_first_fix_beside_the_end_is_not_an_arrival() {
        let mut nav = Navigator::new(route_with_a_step_per_segment(&[
            (51.50, -0.1000),
            (51.51, -0.1000),
            (51.51, -0.0985),
            (51.50, -0.0985),
        ]));

        // 104 m from the start and 11 m from the end
        let in_the_car_park = nav.update(&Coordinate::new(51.5001, -0.0985));
        assert_eq!(in_the_car_park.status, NavStatus::OffRoute);
        assert_eq!(in_the_car_park.current_step, 0);

        let at_the_start = nav.update(&Coordinate::new(51.5001, -0.1));
        assert_eq!(at_the_start.status, NavStatus::OnRoute);
        assert_eq!(at_the_start.current_step, 0);

        nav.update(&Coordinate::new(51.5099, -0.1));
        nav.update(&Coordinate::new(51.505, -0.0985));
        let at_the_end = nav.update(&Coordinate::new(51.5001, -0.0985));
        assert_eq!(at_the_end.status, NavStatus::Arrived);
    }

    #[test]
    fn test_first_fix_on_a_route_shorter_than_the_off_route_distance() {
        let mut nav = Navigator::new(route_with_a_step_per_segment(&[
            (51.5000, -0.1),
            (51.5003, -0.1),
        ]));

        let at_the_start = nav.update(&Coordinate::new(51.5000, -0.1));
        assert_eq!(at_the_start.status, NavStatus::OnRoute);
        assert_metres(at_the_start.distance_remaining, 33.4);
    }

    /// Genuinely leaving the road still reports off-route.
    #[test]
    fn test_far_from_line_is_off_route() {
        let mut nav = Navigator::new(straight_route());
        let update = nav.update(&Coordinate::new(51.5090, -0.11));
        assert_eq!(update.status, NavStatus::OffRoute);
    }

    /// A route with no steps must not underflow the step index.
    #[test]
    fn test_empty_route_does_not_panic() {
        let mut nav = Navigator::new(Route {
            geometry: vec![Coordinate::new(51.5, -0.1)],
            distance_m: 0.0,
            duration_s: 0.0,
            steps: vec![],
        });
        let update = nav.update(&Coordinate::new(51.5, -0.1));
        assert_eq!(update.status, NavStatus::OffRoute);
    }
}
