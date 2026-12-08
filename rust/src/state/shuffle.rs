use rand::seq::SliceRandom;

/// Fisher-Yates shuffle bag: plays every track in the queue once before reshuffling,
/// and avoids immediately repeating the last played track across cycles.
#[derive(Debug, Default)]
pub struct ShuffleBag {
    bag: Vec<usize>,
    queue_len: usize,
}

impl ShuffleBag {
    pub fn reset(&mut self) {
        self.bag.clear();
        self.queue_len = 0;
    }

    pub fn next_index(&mut self, queue_len: usize, current_index: Option<usize>) -> Option<usize> {
        if queue_len == 0 {
            return None;
        }
        if queue_len == 1 {
            return Some(0);
        }
        if self.queue_len != queue_len || self.bag.is_empty() {
            let mut indices: Vec<usize> = (0..queue_len).collect();
            let mut rng = rand::thread_rng();
            indices.shuffle(&mut rng);
            // Avoid repeating current_index at the start of a fresh bag
            if let Some(cur) = current_index {
                if indices.last() == Some(&cur) && indices.len() > 1 {
                    let last = indices.len() - 1;
                    indices.swap(0, last);
                }
            }
            self.bag = indices;
            self.queue_len = queue_len;
        }

        // Pop until we get one != current_index (if possible)
        while let Some(idx) = self.bag.pop() {
            if Some(idx) != current_index || self.bag.is_empty() {
                return Some(idx);
            }
        }
        Some(0)
    }
}
