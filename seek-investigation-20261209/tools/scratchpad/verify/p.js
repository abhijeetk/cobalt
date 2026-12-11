
// Probe page for seek investigation. ?case=preinit|destroy&src=URL
function P(n){var q=location.search.substr(1).split('&');for(var i=0;i<q.length;i++){var kv=q[i].split('=');if(kv[0]==n)return decodeURIComponent(kv[1]);}return null;}
var v=document.getElementById('v'), c=P('case'), src=P('src');
function log(m){console.log('[Probe] '+(performance.now()/1000).toFixed(3)+' '+m);}
['loadedmetadata','seeking','seeked','playing','waiting','emptied','abort','error'].forEach(function(e){v.addEventListener(e,function(){log(e+' t='+v.currentTime.toFixed(2)+' rs='+v.readyState);});});
function done(){setTimeout(function(){log('Summary: done case='+c);},3000);}
if(c==='preinit'){
  // Seek before the player is initialized: set src then currentTime at once.
  v.src=src; v.currentTime=200; log('set src and currentTime=200 in the same task');
  v.addEventListener('seeked',function(){log('seeked after preinit seek'); v.play(); setTimeout(function(){log('t after 2s='+v.currentTime.toFixed(2)); done();},2000);},{once:true});
}else if(c==='destroy'){
  v.src=src;
  v.addEventListener('playing',function f(){v.removeEventListener('playing',f);
    v.currentTime=500;
    v.addEventListener('seeked',function g(){v.removeEventListener('seeked',g);
      setTimeout(function(){
        log('seek to 100 then destroy after 5ms'); v.currentTime=100;
        setTimeout(function(){log('destroying: removeAttribute(src)+load()'); v.removeAttribute('src'); v.load(); done();},5);
      },1500);});});
  v.play();
}
// [ABHIJEET] PROBE cases for the GetInfo verification.
function after(ms,f){setTimeout(f,ms);}
if(c==='pauseplay'){
  // pause()/play() with no seek, 3 cycles.
  v.src=src;
  v.addEventListener('playing',function f(){v.removeEventListener('playing',f);
    var n=0;
    (function cycle(){
      if(n++>=3){done();return;}
      after(3000,function(){log('pause() at t='+v.currentTime.toFixed(3)); v.pause();
        after(2000,function(){log('play() at t='+v.currentTime.toFixed(3)); v.play(); cycle();});});
    })();});
  v.play();
}else if(c==='pausedseek'){
  // Seeks while already paused (rate already 0), then play.
  v.src=src;
  function onceSeeked(f){v.addEventListener('seeked',function g(){v.removeEventListener('seeked',g);f();});}
  v.addEventListener('playing',function f(){v.removeEventListener('playing',f);
    after(3000,function(){log('pause() at t='+v.currentTime.toFixed(3)); v.pause();
      after(1500,function(){log('paused seek to 300'); onceSeeked(s2); v.currentTime=300;});});});
  function s2(){after(2000,function(){log('paused seek to 100'); onceSeeked(s3); v.currentTime=100;});}
  function s3(){after(2000,function(){log('play() after paused seeks'); v.play(); after(3000,done);});}
  v.play();
}else if(c==='seekonly'){
  // One seek while playing, used with the cancel probe.
  v.src=src;
  v.addEventListener('playing',function f(){v.removeEventListener('playing',f);
    after(2000,function(){log('seek to 300'); v.currentTime=300;
      after(4000,function(){log('t after 4s='+v.currentTime.toFixed(2)); done();});});});
  v.play();
}
