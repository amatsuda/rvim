# frozen_string_literal: true

require_relative 'test_helper'

# With clipboard=unnamedplus, `p` reads the system clipboard, which doesn't
# say whether the text was yanked as a block, as lines or as characters.
class TestClipboardRegisterKind < Test::Unit::TestCase
  # Unlike FakeClipboard, gives back what was written, like the real one.
  class WorkingClipboard
    attr_reader :read

    def write(text)
      @read = text
    end
  end

  def setup
    @clipboard = WorkingClipboard.new
    Rvim::SystemClipboard.stand_in = @clipboard
  end

  def teardown
    Rvim::SystemClipboard.stand_in = nil
  end

  def edit(text, keys, clipboard: 'unnamedplus', copied: nil)
    editor = Rvim::Editor.new(Reline.core.config)
    editor.settings.set(:clipboard, clipboard)
    editor.instance_variable_set(:@buffer_of_lines, text.split('|').map { |l| +l })
    editor.config.editing_mode = :vi_command
    keys.each_char do |ch|
      @clipboard.write(copied) if ch == 'p' && copied
      editor.update(Reline::Key.new(ch, editor.send(:synthesize_key, ch).method_symbol, false))
    end
    editor.buffer_of_lines.join('|')
  end

  def test_block
    assert_equal 'abcab|defde', edit('abc|def', "\x16ljy$p")
    assert_equal "ab\nde", @clipboard.read
    assert_equal 'bac|edf', edit('abc|def', "\x16jdp")
  end

  def test_plus_register
    assert_equal 'abcab|defde', edit('abc|def', "\x16lj\"+y$\"+p", clipboard: '')
  end

  def test_lines
    assert_equal 'abc|def|abc|def', edit('abc|def', 'yjjp')
  end

  def test_text_copied_elsewhere_is_not_a_block
    assert_equal 'abcx|y|def', edit('abc|def', "\x16ljy$p", copied: "x\ny")
    assert_equal 'abc|x|def', edit('abc|def', "\x16ljy$p", copied: "x\n")
  end
end
