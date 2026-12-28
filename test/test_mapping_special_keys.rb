# frozen_string_literal: true

require_relative 'test_helper'

# Keys such as <Left> on the right side of a mapping.
class TestMappingSpecialKeys < Test::Unit::TestCase
  def mapped(map, keys)
    editor = Rvim::Editor.new(Reline.core.config)
    editor.instance_variable_set(:@buffer_of_lines, [+'abc'])
    editor.config.editing_mode = :vi_command
    Rvim::Command.execute(editor, Rvim::Command.parse(map))
    keys.each_char { |ch| editor.feed_key(ch) }
    editor.buffer_of_lines.join('|')
  end

  def test_insert_mode
    assert_equal '(x)abc', mapped('inoremap ( ()<Left>', "i(x\e")
    assert_equal '(x)abc', mapped('imap q ()<Left>', "iqx\e")
    assert_equal 'yabcxz', mapped('inoremap q x<Home>y<End>z', "Aq\e")
    assert_equal 'bc', mapped('inoremap q <Del>', "iq\e")
  end

  def test_normal_mode
    assert_equal 'ac', mapped('nnoremap Q ll<Left>x', 'Q')
  end

  def test_escape_is_still_a_key_of_its_own
    assert_equal 'ab', mapped('inoremap jj <Esc>x', 'Ajj')
  end
end
