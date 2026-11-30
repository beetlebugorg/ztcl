# Chinese (simplified). The language has one form for each count.
msgcat::mcset zh "Hello, %1\$s!" "%1\$s，你好！"
msgcat::mcset zh messages.other "你有 %d 条新消息。"
msgcat::mcset zh "Today is %s." "今天是%s。"
msgcat::mcset zh date.format "%Y年%m月%d日 %A"

# The names of clock format -locale zh.
namespace eval ::tcl::clock {
    ::msgcat::mcset zh DAYS_OF_WEEK_FULL {星期日 星期一 星期二 星期三 星期四 星期五 星期六}
    ::msgcat::mcset zh MONTHS_FULL {一月 二月 三月 四月 五月 六月 七月 八月 九月 十月 十一月 十二月}
}
