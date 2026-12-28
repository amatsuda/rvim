# frozen_string_literal: true

require_relative 'test_helper'
require 'stringio'

# The main loop renders on every tick. Writing an unchanged screen again,
# which hides and shows the cursor, made the cursor flicker.
class TestIdleRedraw < Test::Unit::TestCase
  def setup
    @editor = Rvim::Editor.new(Reline.core.config)
    @editor.config.editing_mode = :vi_command
    @editor.instance_variable_set(:@buffer_of_lines, [+'abc'])
    @screen = Rvim::Screen.new(@editor)
    @editor.screen = @screen
    written
  end

  def written
    stdout = $stdout
    $stdout = StringIO.new
    @editor.redraw_if_resized
    @screen.render
    $stdout.string
  ensure
    $stdout = stdout
  end

  def test_nothing_is_written_when_nothing_changed
    assert_empty written
  end

  def test_changes_are_drawn
    @editor.status_message = 'hello'
    assert_match(/hello/, written)
    assert_empty written
    @editor.config.editing_mode = :vi_insert
    refute_empty written
  end

  def test_everything_is_drawn_when_the_terminal_may_have_changed
    @editor.instance_variable_set(:@resized, true)
    refute_empty written
    assert_empty written
    @editor.feed_key("\x0C")
    refute_empty written
    Rvim::Command.execute(@editor, Rvim::Command.parse('redraw!'))
    refute_empty written
  end
end
