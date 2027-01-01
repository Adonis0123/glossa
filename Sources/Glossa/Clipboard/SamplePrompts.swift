#if DEBUG
import Foundation
import GlossaCore

// WHY: Real prompts are long and structured. Short samples alone hid that nobody could read one in the panel. All of them are invented.
enum SamplePrompts {
    static let all: [(title: String, text: String)] = [
        (UIStrings.text("Plan the supper club", "晚餐会筹备"),
            """
            Act as the host of a small supper club. Twelve guests arrive on Saturday at seven, and the kitchen has one oven, four burners and no dishwasher. Write the plan for the evening from the menu below.

            What I already know:
            - Two guests do not eat fish, one cannot have nuts, and nobody has asked for anything else.
            - The long table seats ten. The round one by the window takes the rest.
            - Music stays low until dessert.

            Work through it in this order:

            1) Menu
               Read all five courses aloud as a guest would hear them. If two of them share a main ingredient, swap the later one.
               * Keep the soup. People come back for it.
               * Bread goes out with the soup and never before it.
               * For each course, name the one thing that can be made the day before.

            2) Timetable
               Start from the moment dessert leaves the kitchen and count backwards in steps of fifteen minutes.
               * Mark every step that needs the oven, with its temperature.
               * Where two of them overlap, move the one that tastes as good lukewarm.
                  + Roast carrots can wait.
                  + The tart cannot.
                  + Plates go in last, at a low heat, so they are warm when the lamb is ready.
               * Leave me ten minutes to change my shirt.

            3) Shopping
               Group the list by shop, not by course. Put a question mark after anything you guessed, and round up for bread, lemons and ice.

            4) The room
               Draw the two tables in words: who sits where, and which pairs should not be neighbours. Candles stay below eye level. Coats go on the bed upstairs.

            If something goes wrong, use these answers without asking:
            - Late guests join at whatever course is on the table.
            - A burnt dish is replaced by cheese and a good story.
            - When the wine runs out, serve the cider and say it was the plan.

            Tone: warm, brief, a little dry. Write for someone who is holding a pan in the other hand, so keep each line short enough to read in one glance.

            End with a card for the fridge door. It has three lines only: the first thing to do on Friday evening, the first thing to do on Saturday morning, and the time at which I have to stop cooking and open the door.
            """),
        (UIStrings.text("Curate the reading corner", "图书角选书"),
            """
            请当一回社区图书角的策展人，为下个月的「夜晚」主题选书，并写好展台上的全部文字。

            开场先写一段导语，八十字以内，读起来像有人在耳边说话。不要用排比，也不要提到「时光」。

            接着挑 {{本数}} 本书，按这个顺序摆：
            （一）靠近门口的一排放薄的、图多的，让路过的人愿意停下来翻两页。
            （二）中间一排放小说。每本配一张卡片：
               • 第一行写书里的一个场景，不写作者生平；
               • 第二行写适合什么时候读，例如雨天、失眠的凌晨，或者等末班车的时候；
               • 第三行留空，给读者自己写。
            （三）最里面放三本难读的。卡片上直接承认它们难读，再说说难在哪里，值不值得。

            灯光用两盏旧台灯，不用射灯。灯罩的颜色和海报里的月亮保持一致，海报上只出现一种蓝。

            借阅登记改成明信片：正面是书名，背面请读者写下读完那天的天气。月底把收到的明信片贴满一面墙，墙的右下角留一块空白，写上「下一位」。

            孩子们周三下午会来，提前把玻璃杯收好，把有插画的那几本挪到矮架上。讲故事的人迟到的话，就先关灯，让大家猜窗外有几种声音。

            最后给我一份两百字的小结，说明哪本书你犹豫过、为什么还是留下了它。写得具体一点，我会原样念给值班的同事听。
            """),
        (UIStrings.text("Write the trail guide for families with small children and a very old dog", "写一份适合带小孩和老狗一起走的山路指南"),
            """
            为这条环湖步道写一份指南，读者带着三岁的孩子和一条走不快的老狗。

            1. 从停车场写到第一张长椅，只说路面、坡度和阴凉。
            2. 每隔一公里给一个理由继续走：
               - 能摸的东西；
               - 能听的声音。
            3. 写明在哪里可以体面地掉头。

            全文不超过四百字，地名后面标出步行时间。
            """),
        (UIStrings.text("Name the ferry", "给渡船起名"),
            """
            Suggest eight names for a small ferry that crosses the bay twice a day.

            - Half of them should be easy to shout.
            - None may contain "sea", "wave" or a person's name.
            - Add the nickname that regulars would use after a week.

            Then pick one and write the sentence the captain says when asked about it.
            """),
        (UIStrings.text("Radio play, first scene", "广播剧第一场"),
            """
            写一场只有声音的戏：两个陌生人被困在电梯里，其中一个人提着一只不肯安静的箱子。

            不写动作提示，只写台词和声音。听众要在第三句台词之前知道箱子里有东西活着，在最后一句才知道是什么。

            台词要短，允许打断，允许听错。
            """),
        (UIStrings.text("Postcard from the lighthouse", "灯塔来信"),
            """
            以灯塔看守人的口吻写一张明信片。

            1. 第一句说天气。
            2. 中间提到一位客人，但不说是谁。
            3. 结尾请收信人带一样东西来。

            正面的图片也描述一下，二十个字以内。
            """),
        (UIStrings.text("Label the spice jars", "香料罐标签"),
            """
            给十二个香料罐写标签。每张只写名字、闻起来像什么，以及放多了会怎样。
            """),
        (UIStrings.text("Explain tides to a six-year-old", "给六岁孩子讲潮汐"),
            """
            用浴缸、橘子和一盏灯解释潮汐。

            - 每句话不超过十五个字。
            - 先让孩子猜，再告诉他答案。
            - 最后留一个今晚就能做的小实验。
            """),
        (UIStrings.text("Judge the pie contest", "馅饼比赛评语"),
            """
            Write a short verdict for each pie.

            1. Say something true about the crust first.
            2. Mention the filling only if it can be praised.
            3. Close with advice for next year, in one line.
            """),
        (UIStrings.text("Water the plants while I am away", "出门时照顾植物"),
            """
            蕨类每天喷一次水，仙人掌不要碰。龟背竹如果垂下来，先看看土，再决定浇不浇。
            """),
        (UIStrings.text("Toast for a quiet wedding", "小型婚礼祝酒词"),
            """
            为一场只有二十个人的婚礼写祝酒词，讲的人不习惯在人前说话。

            开头不要感谢来宾。讲一件两个人一起修东西的小事，让它自己说明问题。全文念完不超过九十秒，结尾那句要适合举杯。
            """),
    ]
}
#endif
