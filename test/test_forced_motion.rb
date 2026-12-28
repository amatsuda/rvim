# frozen_string_literal: true

require_relative 'test_helper'

# v, V and Ctrl-V between an operator and its motion, :help forced-motion.
# Expected values were taken from NeoVim.
class TestForcedMotion < Test::Unit::TestCase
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

  WORDS = 'ab cd ef'
  LINES = 'ab|cd|ef'

  def test_v_toggles_whether_the_last_character_is_included
    assert_edit WORDS, 'wdvb', 'd ef'
    assert_edit WORDS, 'wdve', 'ab d ef'
    assert_edit WORDS, 'dv$', 'f'
    assert_edit WORDS, 'dviw', 'b cd ef'
    assert_edit WORDS, "wcvbX\e", 'Xd ef'
    assert_edit WORDS, 'wgUvb', 'AB Cd ef'
  end

  def test_v_makes_a_linewise_motion_charwise
    assert_edit LINES, 'ldvj', 'ad|ef', [0, 1]
    assert_edit LINES, 'jldvk', 'ad|ef', [0, 1]
    assert_edit LINES, 'ldvju', LINES
  end

  def test_shift_v_makes_it_linewise
    assert_edit LINES, 'ldVl', 'cd|ef'
    assert_edit LINES, 'yVlp', 'ab|ab|cd|ef'
    assert_edit WORDS, 'wdViw', ''
    assert_edit 'ab|cd|ef|gh', 'dVl.', 'ef|gh'
  end

  def test_ctrl_v_makes_it_blockwise
    assert_edit 'abcd|efgh|ij', "ld\x16j", 'acd|egh|ij'
    assert_edit 'abcd|efgh|ij', "lc\x16jX\e", 'aXcd|eXgh|ij'
    assert_edit 'abcdef|gh', "lld\x16ju", 'abcdef|gh'
  end

  def test_escape_cancels
    assert_edit WORDS, "wdv\e", WORDS
  end
end
