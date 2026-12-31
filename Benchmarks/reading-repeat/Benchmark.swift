// Run via Benchmarks/reading-repeat/run.sh from the repository root.
// Compares Romanizer.reading(of:) and Romanizer.romanize(_:languages:) on synthetic
// repeated and unique songs, verifying byte-for-byte identical outputs.
import Foundation
import NaturalLanguage

@main
@MainActor
struct ReadingRepeatBenchmark {
    struct Fixture {
        let name: String
        let lines: [LyricLine]
    }

    static func buildFixtures() -> [Fixture] {
        let jpPool = [
            "雨が降る夜に君を待っている", "駅のホームで時計を見上げた", "次の電車はもうすぐ来るよ",
            "冷たい風が頬を撫でていく", "街の灯りが濡れた道に映る", "傘を閉じて空を見上げてみた",
            "遠い記憶が静かに蘇る", "あの日の約束をまだ覚えてる", "言葉にできない想いを抱えて",
            "季節は巡りまた春が来たね", "桜の花びらが風に舞い散る", "改札を抜けて歩き出す朝",
            "新しい靴がまだ少し硬い", "窓の外には青い空が広がる", "コーヒーの香りが部屋を満たす",
            "古いレコードに針を落とした", "静かなメロディが流れていく", "夕暮れの坂道を自転車で下る",
            "オレンジ色の雲が流れている", "遠くから聞こえる電車の音", "小さなカフェの隅のテーブル",
            "ノートに書いた夢の続き", "夜空に浮かぶ星を数えてた", "流れ星にそっと願いを込める",
            "明日もきっと晴れるといいね", "笑い合った声が耳に残る", "写真の隅に写る懐かしい影",
            "時間だけが静かに過ぎていく", "もう一度だけ会えるなら", "伝えたいことがまだたくさんある",
            "波の音が聞こえる静かな海辺", "白い砂浜に残る二つの足跡", "潮風が髪を優しく揺らした",
            "水平線に沈んでいく赤い太陽", "夜の静けさに包まれた部屋", "時計の針が十二時を指した",
            "窓を叩く雨のリズムを聴く", "眠れない夜に本を開いてみる", "ページをめくる音だけが響く",
            "白い息を吐いて手をこすり合わす", "冬の木立が静かに眠っている", "白い雪が肩に降り積もる朝",
            "温かいスープで心がほどける", "誰かの優しさに触れた瞬間", "迷いながらも前へ進んでいく",
            "小さな光を見つけた気がする", "信じた道を歩いていきたい", "何度転んでもまた立ち上がる",
            "涙の後に虹が空に架かる", "明日の風はどんな匂いがする", "扉を開けて外へ踏み出そう",
            "見慣れた景色が少し違って見える", "長い旅の途中で立ち止まる", "振り返ればたくさんの足跡",
            "ここから始まる新しい物語", "君の笑顔が今もそばにある", "変わっていく街と変わらない心",
            "さよならの代わりにありがとう", "また会う日まで元気でいてね", "星空の下でそっと歌を歌う",
        ]
        let jpChorus = [
            "雨が降る夜に君を待っている", "駅のホームで時計を見上げた",
            "言葉にできない想いを抱えて", "もう一度だけ会えるなら",
            "君の笑顔が今もそばにある", "星空の下でそっと歌を歌う",
            "新しい朝が僕らを呼んでる", "夢の続きを今ここで歌おう",
        ]
        let jpRepeated = Array(jpPool[0..<12]) + jpChorus + Array(jpPool[12..<24]) + jpChorus + Array(jpPool[24..<36]) + jpChorus + Array(jpChorus[0..<4])

        let zhPool = [
            "我们走在夏天的晚风里", "城市的灯光慢慢亮了起来", "街角的咖啡店还开着门",
            "雨水打湿了窗前的绿叶", "远处的火车穿过安静的夜", "手机屏幕上停留着旧消息",
            "时间带走了一些旧的回忆", "月光洒在空荡荡的街道上", "我把未说完的话写进歌里",
            "微风轻轻吹过耳边的发梢", "路口红灯闪烁着橘色的光", "便利店的收音机放着老歌",
            "昨晚的梦境变得有些模糊", "清晨的阳光照进白色房间", "书桌上的茶杯已经凉透了",
            "日历又悄悄翻过了新的一页", "列车窗外的风景飞速倒退", "山顶的云海看起来很温柔",
            "海边吹来带着咸味的海风", "沙滩上的脚印被潮水抚平", "夕阳把天空染成了金黄色",
            "候鸟排成一列飞向了南方", "秋天的落叶铺满了石板路", "冬天呵出的白气很快消散",
            "外套口袋里留着旧的车票", "霓虹倒映在湿润的沥青路", "耳机里循环着那首旧旋律",
            "人群匆匆走过天桥的尽头", "晚霞停留在高楼的玻璃上", "广场的喷泉随着音乐起舞",
            "旧书店里弥漫着纸张香气", "信封里折着去年的老照片", "窗台上的小花终于开了芽",
            "夜深了楼下依然有些喧嚣", "星星躲在厚厚的云层后面", "轻轻关上门走向新的明天",
            "所有的遗憾都会慢慢放下", "心里藏着一个小小的愿望", "希望下次见面还是好天气",
            "走过长长的走廊看见微光", "熟悉的路口换了新的招牌", "把烦恼留给昨天的那场雨",
            "今天的风听起来格外轻快", "慢慢学会和自己温柔相处", "每一步都值得被认真记录",
            "未来还有许多未知的风景", "不怕路途遥远只要心向光", "在平凡的日子里寻找惊喜",
            "抬头看一眼澄澈的蓝天空", "笑声回荡在热闹的小巷里", "傍晚的云朵像柔软的棉花",
            "河面的波纹荡漾着星光点", "桥边的路灯一盏一盏亮起", "单车铃声清脆地穿过林荫",
            "笔记本当中夹着干枯花瓣", "那年的夏天仿佛就在昨天", "重新出发去往更远的地方",
            "愿每一份努力都不会落空", "安静地听着心跳的声音吧", "晚安世界明天见新的自己",
        ]
        let zhChorus = [
            "我们走在夏天的晚风里", "城市的灯光慢慢亮了起来",
            "把烦恼留给昨天的那场雨", "抬头看一眼澄澈的蓝天空",
            "希望下次见面还是好天气", "安静地听着心跳的声音吧",
            "重新出发去往更远的地方", "愿每一份努力都不会落空",
        ]
        let zhRepeated = Array(zhPool[0..<12]) + zhChorus + Array(zhPool[12..<24]) + zhChorus + Array(zhPool[24..<36]) + zhChorus + Array(zhChorus[0..<4])

        let koLines = [
            "비가 내리는 밤거리를 걸어", "너를 기다리며 시간을 세어", "창문 밖으로 달빛이 번져",
            "차가운 바람이 얼굴을 스쳐", "오래된 노래가 흘러나와요", "작은 카페에 불이 켜졌어",
            "기차가 천천히 역에 들어와", "조용한 새벽에 눈을 떴어", "따뜻한 커피 한 잔을 마셔",
            "내일은 조금 더 맑을 거야", "우리의 기억이 별처럼 빛나", "다시 만날 날을 그려봐요",
            "바람에 흩날리는 하얀 꽃잎", "노을이 물드는 언덕을 올라", "발자국 소리가 골목에 울려",
        ]
        let koUnique = (0..<60).map { "\(koLines[$0 % koLines.count]) \($0)" }
        let koChorus = Array(koLines[0..<6])
        let koRepeated = (0..<10).flatMap { i -> [String] in
            i % 2 == 0 ? koChorus : (0..<6).map { "\(koLines[(i + $0) % koLines.count]) \(i)" }
        }

        let mixedChorus = [
            "東京の駅で時計を見ている",
            "Turn it up into the night sky",
            "车站的钟慢慢快了三分钟",
            "기차가 조용히 도착했습니다",
            "次の電車はいつ来るのかな",
            "♪",
        ]
        var mixedRepeated: [String] = []
        for i in 0..<10 {
            if i % 2 == 0 {
                mixedRepeated.append(contentsOf: mixedChorus)
            } else {
                mixedRepeated.append(jpPool[i])
                mixedRepeated.append("We keep running through the quiet evening \(i)")
                mixedRepeated.append(zhPool[i])
                mixedRepeated.append("오늘 밤도 별이 빛나고 있어 \(i)")
                mixedRepeated.append(jpPool[i + 15])
                mixedRepeated.append("♪")
            }
        }

        var mixedUnique: [String] = []
        for i in 0..<15 {
            mixedUnique.append(jpPool[i])
            mixedUnique.append(zhPool[i])
            mixedUnique.append(koLines[i])
            mixedUnique.append("Walking down the quiet street under amber lights \(i)")
        }

        let ruPool = [
            "Я иду под дождём по пустой улице", "Город ещё спит в тишине утра",
            "Огни витрин отражаются в мокром асфальте", "Холодный ветер листает страницы осени",
            "Последний поезд уходит на север", "В окне напротив горит тёплый свет",
            "Звёзды прячутся за серыми облаками", "Тихая музыка звучит из старого радио",
            "Мы снова встретимся когда придёт весна", "Следы на снегу исчезают к рассвету",
            "Я помню каждый твой тихий взгляд", "Река несёт листья к дальнему морю",
            "Фонари зажигаются один за другим", "Утренний туман окутал старый парк",
            "Время течёт сквозь пальцы как вода",
        ]
        let ruUnique = (0..<60).map { "\(ruPool[$0 % ruPool.count]) \($0)" }
        let ruChorus = Array(ruPool[0..<6])
        let ruRepeated = (0..<10).flatMap { i -> [String] in
            i % 2 == 0 ? ruChorus : (0..<6).map { "\(ruPool[(i + $0) % ruPool.count]) \(i)" }
        }

        let enUnique = (0..<48).map { "The parcel was delivered to desk number \($0) before noon" }
        let enChorus = [
            "I left the porch light burning late",
            "You were walking down the quiet road",
            "Tell me when the summer ends again",
            "I will wait for you right here at home",
        ]
        let enRepeated = (0..<12).flatMap { i -> [String] in
            i % 2 == 0 ? enChorus : (0..<4).map { "The station clock strikes \($0 + i) in the rain" }
        }

        let benchMixed = ["東京の駅で時計を見ています", "The station clock shows twelve minutes past",
                          "车站的钟快了三分钟", "기차가 도착했습니다", "♪", "次の電車は何時ですか"]
        let benchMixed60 = (0..<60).map { i in
            let t = benchMixed[i % benchMixed.count]
            return t == "♪" ? t : "\(t) \(i)"
        }
        let benchMixed600 = (0..<600).map { i in
            let t = benchMixed[i % benchMixed.count]
            return t == "♪" ? t : "\(t) \(i)"
        }
        let jpRepeated600 = (0..<600).map { jpPool[$0 % 20] }

        func wrap(_ name: String, _ texts: [String]) -> Fixture {
            Fixture(name: name, lines: texts.enumerated().map { LyricLine(id: $0, time: Double($0 * 4), text: $1) })
        }

        return [
            wrap("JP repeated (64)", jpRepeated),
            wrap("JP unique (60)", jpPool),
            wrap("ZH repeated (64)", zhRepeated),
            wrap("ZH unique (60)", zhPool),
            wrap("Mixed repeated (60)", mixedRepeated),
            wrap("Mixed unique (60)", mixedUnique),
            wrap("KO repeated (60)", koRepeated),
            wrap("KO unique (60)", koUnique),
            wrap("RU repeated (60)", ruRepeated),
            wrap("RU unique (60)", ruUnique),
            wrap("EN repeated (48)", enRepeated),
            wrap("EN unique (48)", enUnique),
            wrap("Bench mixed unique (60)", benchMixed60),
            wrap("Bench mixed unique (600)", benchMixed600),
            wrap("JP repeated (600, 20u)", jpRepeated600),
        ]
    }

    static func sameUTF8(_ a: [Int: String], _ b: [Int: String]) -> Bool {
        guard a.count == b.count else { return false }
        for (k, lhs) in a {
            guard let rhs = b[k], lhs.utf8.elementsEqual(rhs.utf8) else { return false }
        }
        return true
    }

    static func median(_ xs: [Double]) -> Double {
        let s = xs.sorted()
        return s[s.count / 2]
    }

    static func main() async {
        let fixtures = buildFixtures()
        for f in fixtures {
            let b = await BaseRomanizer.reading(of: f.lines)
            let a = await Romanizer.reading(of: f.lines)
            precondition(b.languages == a.languages, "Language mismatch in \(f.name)")
            precondition(sameUTF8(b.romanized, a.romanized), "UTF-8 mismatch in \(f.name)")
        }

        let trials = 21
        print("Fixture                  |  Base tot ->   New tot ( delta) |  Base rom ->   New rom ( delta)")
        print(String(repeating: "-", count: 96))

        for f in fixtures {
            let langs = BaseRomanizer.lineLanguages(of: f.lines)
            var bTot = [Double](), aTot = [Double]()
            var bRom = [Double](), aRom = [Double]()

            for i in 0...trials {
                let firstNew = (i % 2 == 1)
                func runBase() async {
                    let t0 = DispatchTime.now().uptimeNanoseconds
                    let r = await BaseRomanizer.reading(of: f.lines)
                    let t1 = DispatchTime.now().uptimeNanoseconds
                    let r0 = DispatchTime.now().uptimeNanoseconds
                    let m = BaseRomanizer.romanize(f.lines, languages: langs)
                    let r1 = DispatchTime.now().uptimeNanoseconds
                    precondition(sameUTF8(r.romanized, m))
                    if i > 0 {
                        bTot.append(Double(t1 - t0) / 1e6)
                        bRom.append(Double(r1 - r0) / 1e6)
                    }
                }
                func runNew() async {
                    let t0 = DispatchTime.now().uptimeNanoseconds
                    let r = await Romanizer.reading(of: f.lines)
                    let t1 = DispatchTime.now().uptimeNanoseconds
                    let r0 = DispatchTime.now().uptimeNanoseconds
                    let m = Romanizer.romanize(f.lines, languages: langs)
                    let r1 = DispatchTime.now().uptimeNanoseconds
                    precondition(sameUTF8(r.romanized, m))
                    if i > 0 {
                        aTot.append(Double(t1 - t0) / 1e6)
                        aRom.append(Double(r1 - r0) / 1e6)
                    }
                }
                if firstNew {
                    await runNew()
                    await runBase()
                } else {
                    await runBase()
                    await runNew()
                }
            }

            let bt = median(bTot), at = median(aTot)
            let br = median(bRom), ar = median(aRom)
            let dt = (at - bt) / bt * 100
            let dr = (ar - br) / br * 100
            print(String(
                format: "%-24s | %6.3f ms -> %6.3f ms (%+5.1f%%) | %6.3f ms -> %6.3f ms (%+5.1f%%)",
                (f.name as NSString).utf8String!,
                bt, at, dt, br, ar, dr
            ))
        }
    }
}
