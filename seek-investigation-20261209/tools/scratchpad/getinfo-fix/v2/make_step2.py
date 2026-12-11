import sys
p = sys.argv[1]
s = open(p).read()
def rep(old, new):
    global s
    assert s.count(old) == 1, old[:70]
    s = s.replace(old, new)

rep('''  bool _seekPending;
}
''', '''  bool _seekPending;

  /**
   *  @brief Token of the periodic time observer that refreshes |_startDate|.
   *      Only accessed on the main thread.
   */
  id _dateObserver;

  /**
   *  @brief Serial queue on which |_dateObserver| runs. Reading
   *      AVPlayerItem.currentDate there may block that queue only.
   */
  dispatch_queue_t _dateObserverQueue;

  /**
   *  @brief The date of media time 0 as seconds since 1970, or 0 if playback
   *      is not mapped to a date. Protected by @synchronized(self).
   */
  NSTimeInterval _startDate;
}
''')

rep('''    _insufficientExternalProtection = false;

    CGRect frame''', '''    _insufficientExternalProtection = false;
    _dateObserverQueue =
        dispatch_queue_create("dateObserverQueue", DISPATCH_QUEUE_SERIAL);

    CGRect frame''')

rep('''  _playerView.player = _player;

  // The player may''', '''  _playerView.player = _player;

  // AVPlayerItem.currentDate blocks like AVPlayer.currentTime, so it is read
  // here instead of in SbPlayerGetInfo().
  __weak SBDApplicationPlayer* weakSelf = self;
  __weak AVPlayer* weakPlayer = _player;
  _dateObserver = [_player
      addPeriodicTimeObserverForInterval:CMTimeMake(1, 1)
                                   queue:_dateObserverQueue
                              usingBlock:^(CMTime time) {
                                [weakSelf updateStartDate:weakPlayer];
                              }];

  // The player may''')

rep('''- (NSTimeInterval)currentDate {
  return _player.currentItem.currentDate.timeIntervalSince1970;
}''', '''- (NSTimeInterval)currentDate {
  NSTimeInterval startDate;
  @synchronized(self) {
    startDate = _startDate;
  }
  if (!startDate) {
    return 0;
  }
  return startDate + self.currentMediaTime / 1000000.0;
}

// Runs on |_dateObserverQueue|. A sample is kept only if no seek was pending
// when it started and no seek started while it was read, because during a
// seek currentDate and currentTime may disagree.
- (void)updateStartDate:(AVPlayer*)player {
  int ticket;
  @synchronized(self) {
    if (_seekPending) {
      return;
    }
    ticket = _seekTicket;
  }
  AVPlayerItem* item = player.currentItem;
  NSDate* date = item.currentDate;
  CMTime time = item.currentTime;
  @synchronized(self) {
    if (_seekPending || _seekTicket != ticket) {
      return;
    }
    _startDate = date && CMTIME_IS_NUMERIC(time)
                     ? date.timeIntervalSince1970 - CMTimeGetSeconds(time)
                     : 0;
  }
}''')

rep('''- (void)removePlayerNotifications {
''', '''- (void)removePlayerNotifications {
  if (_dateObserver) {
    // A block already running may still finish; it holds weak references.
    [_player removeTimeObserver:_dateObserver];
    _dateObserver = nil;
  }
''')
open(p, 'w').write(s)
