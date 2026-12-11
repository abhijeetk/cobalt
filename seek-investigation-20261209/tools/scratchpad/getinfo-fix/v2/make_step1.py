import sys
p = sys.argv[1]
s = open(p).read()
def rep(old, new):
    global s
    assert s.count(old) == 1, old[:70]
    s = s.replace(old, new)

rep('''  bool _insufficientExternalProtection;
}
''', '''  bool _insufficientExternalProtection;

  /**
   *  @brief The target of the last seek, in microseconds. Reported as the
   *      current media time while |_seekPending|. Protected by
   *      @synchronized(self).
   */
  NSInteger _seekTime;

  /**
   *  @brief The ticket of the last seek. Protected by @synchronized(self).
   */
  int _seekTicket;

  /**
   *  @brief Whether the last seek has not completed yet. Protected by
   *      @synchronized(self).
   */
  bool _seekPending;
}
''')

rep('''- (NSInteger)currentMediaTime {
  if (!_player) {
    return 0;
  }
  CMTime currentTime = _player.currentTime;
  if (!currentTime.timescale) {
    return -1;
  }
  float time = (float)currentTime.value / currentTime.timescale;
  return time * 1000000;
}''', '''- (NSInteger)currentMediaTime {
  // Called from SbPlayerGetInfo() on the StarboardRenderer thread, which must
  // not block. AVPlayer.currentTime blocks for tens of ms after a seek or a
  // rate change. The item's timebase is read without blocking, but keeps the
  // pre-seek time until the seek completes, so report the seek target until
  // then, like SbPlayerPrivateImpl::Seek().
  @synchronized(self) {
    if (_seekPending) {
      return _seekTime;
    }
  }
  AVPlayerItem* item = _player.currentItem;
  CMTimebaseRef timebase = item.timebase;
  if (!timebase) {
    return 0;
  }
  CMTime time = CMTimebaseGetTime(timebase);
  if (!CMTIME_IS_NUMERIC(time)) {
    return -1;
  }
  return CMTimeConvertScale(time, 1000000, kCMTimeRoundingMethod_Default)
      .value;
}''')

rep('''  [self updatePlayerState:kSbPlayerStatePrerolling];
  __weak SBDApplicationPlayer* weakSelf = self;
  [_player seekToTime:CMTimeMake(currentMediaTime, 1000000)
        toleranceBefore:kCMTimeZero
         toleranceAfter:kCMTimeZero
      completionHandler:^(BOOL finished) {
        SBDApplicationPlayer* strongSelf = weakSelf;
        if (!strongSelf) {
          return;
        }
        [strongSelf updatePlayerState:kSbPlayerStatePresenting];''', '''  [self updatePlayerState:kSbPlayerStatePrerolling];
  const int seekTicket = _ticket;
  __weak SBDApplicationPlayer* weakSelf = self;
  [_player seekToTime:CMTimeMake(currentMediaTime, 1000000)
        toleranceBefore:kCMTimeZero
         toleranceAfter:kCMTimeZero
      completionHandler:^(BOOL finished) {
        SBDApplicationPlayer* strongSelf = weakSelf;
        if (!strongSelf) {
          return;
        }
        @synchronized(strongSelf) {
          if (strongSelf->_seekTicket == seekTicket) {
            strongSelf->_seekPending = false;
          }
        }
        [strongSelf updatePlayerState:kSbPlayerStatePresenting];''')

rep('''- (void)seekTo:(NSInteger)time ticket:(int)ticket {
  dispatch_async(dispatch_get_main_queue(), ^{''', '''- (void)seekTo:(NSInteger)time ticket:(int)ticket {
  @synchronized(self) {
    _seekTime = time;
    _seekTicket = ticket;
    _seekPending = true;
  }
  dispatch_async(dispatch_get_main_queue(), ^{''')
open(p, 'w').write(s)
