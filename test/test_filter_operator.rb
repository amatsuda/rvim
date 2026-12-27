# frozen_string_literal: true

require_relative 'test_helper'

# The `!` operator. Expected values were taken from NeoVim.
class TestFilterOperator < Test::Unit::TestCase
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

  def test_dot
    assert_edit 'b|a|d|c', "!jsort\r2j.", 'a|b|c|d'
    assert_edit 'b|a|d|c', "!!tr a-z A-Z\rj.", 'B|A|d|c'
    assert_edit 'b|a|d|c', "!!tr a-z A-Z\rj:s/$/_/\rj.", 'B|a_|D|c'
  end

  def test_macro
    assert_edit 'b|a|d|c', "qx!jsort\rq2j@x", 'a|b|c|d'
  end

  def test_counts
    assert_edit 'c|b|a|z', "!2jsort\r", 'a|b|c|z', [0, 0]
    assert_edit 'c|b|a|z', "2!jsort\r", 'a|b|c|z'
    assert_edit 'c|b|a|z', "3!!sort\r", 'a|b|c|z'
    assert_edit 'c|b|a|z', "!3!sort\r", 'a|b|c|z'
    assert_edit 'c|b|a|z', "jj!2ksort\r", 'a|b|c|z'
    assert_edit 'c|b|a|z', "!2Gsort\r", 'b|c|a|z'
  end

  def test_repeat_with_a_count
    assert_edit 'c|b|a|z|y|x', "!2jsort\rG2k.", 'a|b|c|x|y|z'
    assert_edit 'a|b|c|d', "!!tr a-z A-Z\rj2.", 'A|B|C|d'
    assert_edit 'c|b|a|z|y|x', "qq!2jsort\rqG2k@q", 'a|b|c|x|y|z'
  end

  def test_text_objects
    assert_edit 'c|b|a||z|y', "!ipsort\r", 'a|b|c||z|y'
  end

  def test_motions
    assert_edit 'c|b|a||z|y', "!}sort\r", 'a|b|c||z|y'
    assert_edit 'c|b|a|z', "jj!ggsort\r", 'a|b|c|z'
    assert_edit 'c|b|a', "!wtr a-z A-Z\r", 'C|b|a'
    assert_edit 'c|b|a', "!/a\rsort\r", 'b|c|a'
    assert_edit 'c|b|a|z', "jjmagg!'asort\r", 'a|b|c|z'
  end

  def test_escape_cancels
    assert_edit 'c|b|a', "!\ex", '|b|a'
    assert_edit 'c|b|a', "!2\ex", '|b|a'
    assert_edit 'c|b|a', "!/a\ex", '|b|a'
  end

  def test_a_blank_last_line_is_kept
    assert_edit 'c|b|a||z|y', "!apsort\r", '|a|b|c|z|y'
    assert_edit 'a||b', ":1,2!cat\r", 'a||b'
    assert_edit 'a||b', ":2!cat\r", 'a||b'
  end

  def test_equalprg_keeps_blank_lines
    editor = Rvim::Editor.new(Reline.core.config)
    editor.settings.set(:equalprg, 'cat')
    editor.instance_variable_set(:@buffer_of_lines, ['a', '', 'b'].map { |l| +l })
    editor.apply_equal_to_lines(1, 1)
    editor.apply_equal_to_lines(0, 1)
    assert_equal ['a', '', 'b'], editor.buffer_of_lines
  end
end
