# frozen_string_literal: true

require_relative 'test_helper'

# Ctrl-R in insert mode. Expected values were taken from NeoVim.
class TestInsertRegister < Test::Unit::TestCase
  def assert_edit(text, keys, expected, cursor = nil, **options)
    lines = text.split('|')
    editor = Rvim::Editor.new(Reline.core.config)
    editor.settings.set(:clipboard, '')
    options.each { |name, value| editor.settings.set(name, value) }
    editor.instance_variable_set(:@buffer_of_lines, lines.map { |l| +l })
    editor.instance_variable_set(:@undo_redo_history, [[lines.map { |l| +l }, 0, 0]])
    editor.instance_variable_set(:@undo_redo_index, 0)
    editor.config.editing_mode = :vi_command
    keys.each_char do |ch|
      sym = editor.send(:synthesize_key, ch).method_symbol
      editor.update(Reline::Key.new(ch, sym, false))
    end
    assert_equal expected, editor.buffer_of_lines.join('|'), keys
    assert_equal cursor, [editor.line_index, editor.byte_pointer], keys if cursor
  end


  def test_characters
    assert_edit 'foo bar', "ywA\x12\"\e", 'foo barfoo ', [0, 10]
    assert_edit 'foo bar', "\"aywA\x12a!\e", 'foo barfoo !', [0, 11]
    assert_edit 'あい', "ylA\x12\"\e", 'あいあ', [0, 6]
    assert_edit 'foo bar', "ywcw\x12\"\x12\"\e", 'foofoo bar'
    assert_edit 'ab|cb', ":s/b/X/\rA\x12:\e", 'aXs/b/X/|cb'
  end

  def test_lines
    assert_edit 'foo|bar', "yyjA\x12\"x\e", 'foo|barfoo|x', [2, 0]
    assert_edit 'foo|bar', "yyjI\x12\"\e", 'foo|foo|bar', [2, 0]
  end

  def test_block
    assert_edit 'abc|def', "l\x16ljyA\x12\"x\e", 'abcbc|efx|def', [1, 2]
  end

  def test_is_indented_like_typed_text
    assert_edit '  foo|bar', "yyA\x12\"x\e", '  foo  foo|  x|bar', autoindent: true
  end

  def test_ctrl_o_does_not_indent
    assert_edit '  foo|bar', "yyo\x12\x0F\"x\e", '  foo|  foo|x  |bar', autoindent: true
  end

  def test_ctrl_r_twice
    assert_edit 'foo|bar', "yyjA\x12\x12\"x\e", 'foo|barfoo|x'
  end

  def test_is_part_of_the_insert
    assert_edit 'foo bar', "yw3A\x12\"\e", 'foo barfoo foo foo '
    assert_edit 'foo bar', "ywA\x12\"\e.", 'foo barfoo foo '
    assert_edit 'foo bar', "ywA-\x12\"\eu", 'foo bar'
  end

  def test_replace_mode
    assert_edit 'foo bar', "wyw0R\x12\"\e", 'bar bar', [0, 2]
  end

  def test_escape_only_cancels_the_register
    assert_edit 'foo bar', "ywA\x12\ex\e", 'foo barx'
  end

  def test_expression_is_not_typed_into_the_text
    assert_edit 'foo', "A\x12=1+2\r!\e", 'foo!'
  end
end
