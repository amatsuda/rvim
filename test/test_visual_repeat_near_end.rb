# frozen_string_literal: true

require_relative 'test_helper'

# Repeating a change of selected lines with fewer lines left.
class TestVisualRepeatNearEnd < Test::Unit::TestCase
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

  def test_too_few_lines
    assert_edit 'ab|cd|ef|gh', 'VjdG.', 'ef|gh'
    assert_edit 'ab|cd|ef', 'vjdG.', 'd|ef'
    assert_edit 'ab|cd|ef|gh', 'Vj>G.', '  ab|  cd|ef|gh'
  end

  def test_too_few_lines_for_a_count
    assert_edit 'a|b|c|d', 'Vjd3.', 'c|d'
    assert_edit 'a|b|c|d|e|f|g|h|i', 'Vjd2.', 'h|i'
    assert_edit 'a|b|c|d|e|f|g|h|i|j', 'Vjd2..', 'h|i|j'
  end

  def test_enough_lines
    assert_edit 'ab|cd|ef|gh', 'Vjd.', ''
    assert_edit 'ab|cd|ef', 'vd.', '|cd|ef'
  end

  def test_not_the_lines_of_an_earlier_selection
    assert_edit 'ab|cd|ef', 'Vj>xG.', '  b|  cd|f'
  end
end
