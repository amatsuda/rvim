# frozen_string_literal: true

require_relative 'test_helper'

# Special keys in abbreviations, and names with other characters than letters.
class TestAbbreviationKeys < Test::Unit::TestCase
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

  def test_special_keys
    assert_edit 'yz', ":iab foo a<CR>b\rifoo c\e", 'a|b cyz', [1, 2]
    assert_edit 'yz', ":iab foo ()<Left>\rifoo\ex", ')yz'
    assert_edit 'yz', ":iab foo x<BS>y\rifoo \e", 'y yz'
    assert_edit 'yz', ":iab foo a<lt>b\rifoo \e", 'a<b yz'
  end

  def test_undo_dot_and_count
    assert_edit 'yz', ":iab foo a<CR>b\rifoo c\eu", 'yz'
    assert_edit 'yz', ":iab foo a<CR>b\rAfoo \e.", 'yza|b a|b '
    assert_edit 'yz', ":iab foo a<CR>b\r2ifoo \e", 'a|b a|b yz'
  end

  # Expected values were taken from NeoVim.
  def test_names_that_end_with_a_letter
    assert_edit 'yz', ":iab #i inc\ri#i x\e", 'inc xyz'
    assert_edit 'yz', ":iab #i inc\ria#i x\e", 'ainc xyz'
    assert_edit 'yz', ":iab #i inc\ri##i x\e", '##i xyz'
    assert_edit 'yz', ":iab ab bar\ri#ab x\e", '#bar xyz'
    assert_edit 'yz', ":iab ab bar\ricab x\e", 'cab xyz'
  end

  def test_names_that_end_with_a_symbol
    assert_edit 'yz', ":iab ;; bar\ri;;\e", 'baryz'
    assert_edit 'yz', ":iab ;; bar\ri;; x\e", ';; xyz'
  end

  def test_on_the_command_line
    assert_edit 'yz', ":cab #q s/y/X\r:#q\r", 'Xz'
  end
end
