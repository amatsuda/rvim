# frozen_string_literal: true

require_relative 'test_helper'

# x / X / D / C put the text they delete in a register. Expected values
# were taken from NeoVim.
class TestDeleteCharRegisters < Test::Unit::TestCase
  def setup
    @editor = Rvim::Editor.new(Reline.core.config)
    @editor.settings.set(:clipboard, '')
  end

  def type(keys)
    keys.each_char do |ch|
      sym = @editor.send(:synthesize_key, ch).method_symbol
      @editor.update(Reline::Key.new(ch, sym, false))
    end
  end

  def assert_edit(lines, keys, expected, deleted, cursor: nil)
    @editor.instance_variable_set(:@buffer_of_lines, lines.map { |l| +l })
    @editor.instance_variable_set(:@line_index, 0)
    @editor.instance_variable_set(:@byte_pointer, 0)
    @editor.instance_variable_set(:@undo_redo_history, [[lines.map { |l| +l }, 0, 0]])
    @editor.instance_variable_set(:@undo_redo_index, 0)
    @editor.config.editing_mode = :vi_command
    @editor.write_register('old', :char)
    type(keys)
    assert_equal expected, @editor.buffer_of_lines, keys
    assert_equal deleted, @editor.read_register.text, keys
    assert_equal cursor, @editor.byte_pointer, keys if cursor
  end

  def test_x
    assert_edit ['abc'], 'x', ['bc'], 'a', cursor: 0
    assert_edit ['abc'], '$x', ['ab'], 'c', cursor: 1
    assert_edit ['abc'], '3x', [''], 'abc', cursor: 0
    assert_edit ['abc'], '9x', [''], 'abc', cursor: 0
    assert_edit ['あいう'], '2x', ['う'], 'あい', cursor: 0
    assert_edit ['', 'b'], 'x', ['', 'b'], 'old'
  end

  def test_xp_swaps_two_characters
    assert_edit ['abc'], 'xp', ['bac'], 'a', cursor: 1
  end

  def test_X
    assert_edit ['abc'], '$X', ['ac'], 'b', cursor: 1
    assert_edit ['abc'], '$2X', ['c'], 'ab', cursor: 0
    assert_edit ['abc'], '$9X', ['c'], 'ab', cursor: 0
    assert_edit ['あいう'], '$X', ['あう'], 'い', cursor: 3
    assert_edit ['abc'], 'X', ['abc'], 'old'
  end

  def test_D
    assert_edit ['abc', 'd'], 'lD', ['a', 'd'], 'bc', cursor: 0
    assert_edit %w[abc def ghi], 'l2D', %w[a ghi], "bc\ndef", cursor: 0
    assert_edit ['', 'b'], 'D', ['', 'b'], 'old'
  end

  def test_C
    assert_edit ['abc', 'd'], "lCx\e", ['ax', 'd'], 'bc'
    assert_edit ['', 'b'], "Cx\e", ['x', 'b'], 'old'
  end

  def test_undo_and_dot
    assert_edit ['abc'], 'xu', ['abc'], 'a'
    assert_edit ['abcd'], 'x.', ['cd'], 'b'
  end

  def test_register_prefix
    assert_edit ['abc'], '"qx', ['bc'], 'a'
    assert_equal 'a', @editor.read_register('q').text
    assert_edit ['abc'], '"_x', ['bc'], 'old'
    assert_edit ['abc'], '"_D', [''], 'old'
  end
end
