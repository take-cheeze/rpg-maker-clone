- `scripts/bc2cpp-rpg/native_result_facts_check.rb` audits bc2cpp's self-result
  facts (`RGSS::Rect#set` answers its receiver) and checks the generated code
  uses them, once the pinned nfcxx has them.
