- **RPG2000 interpreter**: the branch markers that only skip to their block's
  end (Else, the battle/shop/inn result branches, a Show Choices option) are
  looked up in one table instead of one `when` arm each, the no-op markers fall
  to the `else`, and the 0/non-zero parameter tests share
  `Interpreter#param_on?`. The Wio firmware shrinks by about 1.4 KB.
