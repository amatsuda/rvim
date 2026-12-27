# frozen_string_literal: true

require_relative 'test_helper'
require 'io/console'
require 'pty'
require 'rbconfig'
require 'tmpdir'

# When the terminal goes away without a (deliverable) SIGHUP, rvim must
# notice from the failing I/O and exit rather than spin in the main loop.
class TestTerminalClosed < Test::Unit::TestCase
  ROOT = File.expand_path('..', __dir__)

  def setup
    @dir = Dir.mktmpdir
    @file = File.join(@dir, 'work.txt')
    File.write(@file, "original\n")
    @err = File.join(@dir, 'stderr')
  end

  def teardown
    if @pid
      Process.kill(:KILL, @pid)
      Process.wait(@pid)
    end
    FileUtils.remove_entry(@dir)
  end

  def test_exits_when_the_terminal_disappears
    master, slave = PTY.open
    slave.winsize = [24, 80]
    # Not a session leader, so closing the master sends no SIGHUP.
    spawn_rvim(in: slave, out: slave)
    slave.close
    read_until(master, 'original')
    master.write('iunsaved ')
    read_until(master, 'unsaved')
    master.close

    assert_exits_cleanly
    assert_equal "original\n", File.read(@file)
    recovered = Dir[File.join(@dir, 'rvim/recover/work.txt.*')]
    assert_equal ["unsaved original\n"], recovered.map { |f| File.read(f) }
  end

  def test_exits_when_only_input_reaches_eof
    spawn_rvim(in: File::NULL, out: File::NULL)
    assert_exits_cleanly
  end

  private

  def spawn_rvim(**io)
    env = { 'XDG_STATE_HOME' => @dir, 'XDG_CONFIG_HOME' => @dir, 'TERM' => 'xterm-256color' }
    @pid = spawn(env, RbConfig.ruby, '-I', File.join(ROOT, 'lib'), File.join(ROOT, 'exe/rvim'),
                 '--clean', @file, err: @err, **io)
  end

  def read_until(io, text)
    seen = +''
    deadline = Time.now + 20
    until seen.gsub(/\e\[[\d;?]*[A-Za-z]/, '').include?(text)
      flunk "never saw #{text.inspect}" unless io.wait_readable([deadline - Time.now, 0].max)
      seen << io.readpartial(4096).force_encoding(Encoding::UTF_8).scrub
    end
  end

  def assert_exits_cleanly
    status = nil
    deadline = Time.now + 20
    until status || Time.now > deadline
      _, status = Process.wait2(@pid, Process::WNOHANG)
      sleep 0.05 unless status
    end
    assert_not_nil status, 'rvim kept running after losing its terminal'
    @pid = nil
    assert_equal 1, status.exitstatus
    assert_match(/terminal/, File.read(@err))
    assert_not_match(/\.rb:\d+/, File.read(@err), 'no backtrace')
    assert_false File.exist?(File.join(@dir, 'rvim/rvim.log')), 'not an internal error'
  end
end
