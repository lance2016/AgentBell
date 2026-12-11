//! A made-up display name, so nothing on the network names the person until they pick
//! a name themselves.

const ADJECTIVES: [&str; 16] = [
    "认真的",
    "好奇的",
    "安静的",
    "快乐的",
    "勇敢的",
    "机灵的",
    "温柔的",
    "淡定的",
    "勤快的",
    "爱笑的",
    "靠谱的",
    "细心的",
    "热心的",
    "沉稳的",
    "活泼的",
    "低调的",
];
const ANIMALS: [&str; 16] = [
    "水獭",
    "海豹",
    "企鹅",
    "熊猫",
    "狐狸",
    "考拉",
    "刺猬",
    "松鼠",
    "海豚",
    "柯基",
    "仓鼠",
    "羊驼",
    "浣熊",
    "鲸鱼",
    "猫头鹰",
    "兔子",
];

pub fn random_name() -> String {
    let bytes = *uuid::Uuid::new_v4().as_bytes();
    let adjective = ADJECTIVES[bytes[0] as usize % ADJECTIVES.len()];
    let animal = ANIMALS[bytes[1] as usize % ANIMALS.len()];
    format!("{adjective}{animal}")
}
