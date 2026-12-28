# frozen_string_literal: true

require_relative 'test_helper'
require 'tmpdir'

# :bufdo and :argdo leave an undo step in every buffer that they change.
class TestDoCommandsUndo < Test::Unit::TestCase
  def assert_undoable(command)
    Dir.mktmpdir do |dir|
      paths = %w[a b c].map { |name| File.join(dir, name).tap { |path| File.write(path, "x#{name}\n") } }
      editor = Rvim::Editor.new(Reline.core.config)
      editor.config.editing_mode = :vi_command
      type = ->(keys) { keys.each_char { |ch| editor.feed_key(ch) } }
      paths.each { |path| type.(":e #{path}\r") }
      editor.set_arg_list(paths)
      type.(":#{command} s/x/Z/\r")
      paths.each do |path|
        type.(":e #{path}\r")
        name = File.basename(path)
        assert_equal ["Z#{name}"], editor.buffer_of_lines
        type.('u')
        assert_equal ["x#{name}"], editor.buffer_of_lines
      end
    end
  end

  def test_bufdo
    assert_undoable('bufdo')
  end

  def test_argdo
    assert_undoable('argdo')
  end
end
