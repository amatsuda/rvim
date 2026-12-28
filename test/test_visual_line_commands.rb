# frozen_string_literal: true

require_relative 'test_helper'

# D, X, Y, C, S and R in visual mode. Expected values were taken from NeoVim,
# except for the dot, which repeats them as a charwise d or c there.
class TestVisualLineCommands < Test::Unit::TestCase
  def assert_edit(text, keys, expected, cursor = nil)
    lines = text.split('|')
    editor = Rvim::Editor.new(Reline.core.config)
    editor.settings.set(:clipboard, '')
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

  LINES = 'abcd|efgh|ijkl|mnop'

  def test_delete_lines
    %w[D X].each do |key|
      assert_edit LINES, "v#{key}", 'efgh|ijkl|mnop'
      assert_edit LINES, "v$#{key}", 'efgh|ijkl|mnop'
      assert_edit LINES, "lvj#{key}", 'ijkl|mnop'
      assert_edit LINES, "ljvk#{key}", 'ijkl|mnop'
      assert_edit LINES, "lvj#{key}Gp", 'ijkl|mnop|abcd|efgh', [2, 0]
      assert_edit LINES, "lvj#{key}u", LINES
    end
    assert_edit LINES, 'lvj"aD"ap', 'ijkl|abcd|efgh|mnop'
    assert_edit LINES, 'lvDj.', 'efgh|mnop'
  end

  def test_yank_lines
    assert_edit LINES, 'lvjlY', LINES, [0, 0]
    assert_edit LINES, 'lvjlYGp', "#{LINES}|abcd|efgh"
    assert_edit LINES, 'v$YGp', "#{LINES}|abcd"
  end

  def test_change_lines
    %w[C S R].each do |key|
      assert_edit LINES, "lvjl#{key}Z\e", 'Z|ijkl|mnop', [0, 0]
    end
  end

  def test_block
    assert_edit LINES, "l\x16jlD", 'a|e|ijkl|mnop'
    assert_edit LINES, "l\x16jlX", 'ad|eh|ijkl|mnop'
    assert_edit LINES, "l\x16jlCZ\e", 'aZ|eZ|ijkl|mnop', [0, 1]
    assert_edit LINES, "l\x16jlSZ\e", 'Z|ijkl|mnop'
    assert_edit LINES, "l\x16jlRZ\e", 'Z|ijkl|mnop'
    assert_edit LINES, "l\x16jlYGp", 'abcd|efgh|ijkl|mbcnop| fg'
    assert_edit 'abcd|e|ijkl', "ll\x16jjCZ\e", 'abZ|e|ijZ'
    assert_edit 'あいう|えおか', "l\x16jD", 'あ|え'
  end

  def test_gv_keeps_the_kind_of_selection
    assert_edit LINES, 'lvjYgvd', 'agh|ijkl|mnop'
  end
end
