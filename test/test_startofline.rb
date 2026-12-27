# frozen_string_literal: true

require_relative 'test_helper'

# The cursor after linewise commands, with and without 'startofline'. Expected
# values were taken from NeoVim.
class TestStartofline < Test::Unit::TestCase
  def assert_edit(text, keys, expected, cursor = nil, sol: true)
    lines = text.split('|')
    editor = Rvim::Editor.new(Reline.core.config)
    editor.settings.set(:clipboard, '')
    editor.settings.set(:startofline, sol)
    editor.settings.set(:shiftwidth, 2)
    editor.settings.set(:expandtab, true)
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


  def test_first_nonblank
    assert_edit 'abc|  def', 'ldd', '  def', [0, 2]
    assert_edit '  abc|def', 'jdd', '  abc', [0, 2]
    assert_edit 'abc|  def|  gh', 'Vjd', '  gh', [0, 2]
    assert_edit 'abc|  def', 'lG', 'abc|  def', [1, 2]
    assert_edit 'ab|cd', 'l>>', '  ab|cd', [0, 2]
  end

  def test_nosol_keeps_the_column
    assert_edit 'abc|def|ghi', 'ldd', 'def|ghi', [0, 1], sol: false
    assert_edit 'abc|def|ghi', 'ljdk', 'ghi', [0, 1], sol: false
    assert_edit 'abcd|abcd|abcd', 'lljVd', 'abcd|abcd', [1, 2], sol: false
    assert_edit 'あいう|abcdef', 'lldd', 'abcdef', [0, 4], sol: false
    assert_edit 'abc|  def', 'lG', 'abc|  def', [1, 1], sol: false
    assert_edit 'abc|def|  ghi', 'Glgg', 'abc|def|  ghi', [0, 1], sol: false
    assert_edit 'ab|cd|ef', 'jl>k', '  ab|  cd|ef', [0, 1], sol: false
  end

  def test_visual_shift_count
    assert_edit 'ab|cd', 'Vj2>', '    ab|    cd', [0, 4]
    assert_edit '    ab', 'V2<', 'ab', [0, 0]
    assert_edit 'ab|cd', 'V2>j.', '    ab|    cd'
    assert_edit 'abcd', 'V2>x', '    bcd'
  end

  def test_ex_shift_goes_to_the_last_line
    assert_edit 'ab|cd|ef', ":1,2>\r", '  ab|  cd|ef', [1, 2]
    assert_edit 'ab|cd', ":>\r", '  ab|cd', [0, 2], sol: false
  end
end
