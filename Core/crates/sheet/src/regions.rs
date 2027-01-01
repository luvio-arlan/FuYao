//! Index merged and array-formula areas by row interval. Splitting a range
//! into aligned blocks takes at most twice the height of the Excel row tree,
//! even if a single merge covers the entire sheet.
use crate::cell::{Addr, Area, ROWS};
use std::collections::BTreeMap;

#[derive(Default)]
pub struct Regions {
    groups: BTreeMap<u32, Vec<(u32, u32)>>,
}

impl Regions {
    pub fn build(areas: Vec<Area>) -> Self {
        let mut index = Self::default();
        for Area(lo, hi) in areas {
            let (mut left, mut right) = (lo.row - 1 + ROWS, hi.row + ROWS);
            while left < right {
                if left & 1 != 0 {
                    index.groups.entry(left).or_default().push((lo.col, hi.col));
                    left += 1;
                }
                if right & 1 != 0 {
                    right -= 1;
                    index
                        .groups
                        .entry(right)
                        .or_default()
                        .push((lo.col, hi.col));
                }
                left >>= 1;
                right >>= 1;
            }
        }
        for ranges in index.groups.values_mut() {
            ranges.sort_unstable();
            // Prefix maxima also handle overlapping ranges in a malformed document.
            let mut end = 0;
            for (_, to) in ranges {
                end = end.max(*to);
                *to = end;
            }
        }
        index
    }

    pub fn contains(&self, addr: Addr) -> bool {
        if self.groups.is_empty() {
            return false;
        }
        let mut node = ROWS + addr.row - 1;
        while node > 0 {
            if let Some(ranges) = self.groups.get(&node) {
                let n = ranges.partition_point(|&(left, _)| left <= addr.col);
                if n > 0 && ranges[n - 1].1 >= addr.col {
                    return true;
                }
            }
            node >>= 1;
        }
        false
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::cell::COLS;
    #[test]
    fn inclusive_boundaries_and_overlaps_match_direct_search() {
        let mut areas = Vec::new();
        for i in 1..96 {
            let row = 1 + (i * 599) % 281;
            let col = 1 + (i * 493) % 67;
            areas.push(Area(
                Addr { row, col },
                Addr {
                    row: row + i % 17,
                    col: col + i % 9,
                },
            ));
        }
        areas.push(Area(
            Addr { row: 1, col: COLS },
            Addr {
                row: ROWS,
                col: COLS,
            },
        ));
        let regions = Regions::build(areas.clone());
        for row in (1..=305).chain([ROWS - 1, ROWS]) {
            for col in (1..=79).chain([COLS - 1, COLS]) {
                let addr = Addr { row, col };
                assert_eq!(
                    regions.contains(addr),
                    areas.iter().any(|x| x.contains(addr)),
                    "{addr}"
                );
            }
        }
    }
}
