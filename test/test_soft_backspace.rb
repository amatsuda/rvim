# frozen_string_literal: true

require_relative 'test_helper'

# Backspace in insert mode goes back a whole indent step. Expected values were
# taken from NeoVim.
class TestSoftBackspace < Test::Unit::TestCase
  def typed(keys, **settings)
    editor = Rvim::Editor.new(Reline.core.config)
    { tabstop: 8, shiftwidth: 2, softtabstop: 0, expandtab: true, smarttab: true }.merge(settings).each { |k, v| editor.settings.set(k, v) }
    editor.instance_variable_set(:@buffer_of_lines, [+''])
    editor.config.editing_mode = :vi_command
    "i#{keys}".each_char do |ch|
      editor.update(Reline::Key.new(ch, editor.send(:synthesize_key, ch).method_symbol, false))
    end
    editor.buffer_of_lines.first
  end

  def test_in_the_indent
    assert_equal '  x', typed("\t\t\x7Fx")
    assert_equal '    x', typed("     \x7Fx")
    assert_equal 'x', typed("  \x7Fx", shiftwidth: 8)
  end

  def test_after_text
    assert_equal 'ab   x', typed("ab    \x7Fx")
    assert_equal 'ab  x', typed("ab    \x7Fx", softtabstop: 4)
    assert_equal 'ab', typed("abc\x7F", softtabstop: 4)
  end

  def test_a_typed_tab_is_removed_as_a_whole
    assert_equal "\tx", typed("\t\t\x7Fx", expandtab: false)
  end
end
