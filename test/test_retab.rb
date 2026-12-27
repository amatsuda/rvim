# frozen_string_literal: true

require_relative 'test_helper'

# Expected values were taken from NeoVim.
class TestRetab < Test::Unit::TestCase
  def retab(text, command = ':retab', expandtab: true, tabstop: 8)
    @editor = Rvim::Editor.new(Reline.core.config)
    @editor.settings.set(:expandtab, expandtab)
    @editor.settings.set(:tabstop, tabstop)
    @editor.settings.set(:shiftwidth, 2)
    @editor.instance_variable_set(:@buffer_of_lines, text.split('|').map { |l| +l })
    Rvim::Command.execute(@editor, Rvim::Command.parse(command))
    @editor.buffer_of_lines.join('|')
  end

  def test_text_stays_in_its_columns
    assert_equal 'ab      cd      x', retab("ab\tcd\tx")
    assert_equal 'あ      b', retab("あ\tb")
    assert_equal '    ab', retab("\tab", tabstop: 4)
  end

  def test_new_tabstop
    assert_equal "ab\t\tcd", retab("ab\tcd", ':retab 4', expandtab: false)
    assert_equal 4, @editor.settings.get(:tabstop)
    assert_equal 'ab      cd', retab("ab\tcd", ':retab 4')
  end

  def test_without_expandtab_tabs_stay
    assert_equal "ab\tcd", retab("ab\tcd", expandtab: false)
    assert_equal false, @editor.modified
    assert_equal "\tx", retab(" \tx", expandtab: false, tabstop: 4)
  end

  def test_bang_also_converts_spaces
    assert_equal "ab      x  y", retab('ab      x  y', expandtab: false)
    assert_equal "ab\tx  y", retab('ab      x  y', ':retab!', expandtab: false)
  end

  def test_range
    assert_equal "a\tb|a       b|a\tb", retab("a\tb|a\tb|a\tb", ':2retab')
  end

  def test_invalid_argument
    assert_equal "a\tb", retab("a\tb", ':retab x')
    assert_match(/E475/, @editor.status_message)
  end
end
