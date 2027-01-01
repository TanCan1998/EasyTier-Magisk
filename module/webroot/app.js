(function () {
  'use strict';

  var SCRIPT = '/data/adb/modules/easytier_minis/scripts/webui.sh';
  var execCmd = null;
  var timer = null;
  var configFilled = false;
  var busy = false;

  var $ = function (id) { return document.getElementById(id); };

  function shellQuote(value) {
    return "'" + String(value).replace(/'/g, "'\\''") + "'";
  }

  /* KernelSU exposes `kernelsu` as an ES module on new managers and a global
     `ksu` bridge on older ones. Support both, promise and callback forms. */
  function installExec(exec) {
    execCmd = function (command) {
      return Promise.resolve(exec(command)).then(function (result) {
        if (!result || typeof result !== 'object') return { code: 0, out: '', err: '' };
        return {
          code: typeof result.errno === 'number' ? result.errno : 0,
          out: result.stdout || '',
          err: result.stderr || ''
        };
      });
    };
  }

  /* KernelSU's bridge is a raw @JavascriptInterface: the third argument must
     be the NAME of a global callback, not a function object. Passing a
     function silently never calls back — the page then hangs on "读取中". */
  function legacyExec(command) {
    return new Promise(function (resolve, reject) {
      var name = '__ksu_cb_' + Math.random().toString(36).slice(2);
      var done = false;
      function finish(errno, stdout, stderr) {
        if (done) return;
        done = true;
        delete window[name];
        resolve({ code: errno || 0, out: stdout || '', err: stderr || '' });
      }
      window[name] = finish;
      try {
        var ret = window.ksu.exec(command, JSON.stringify({}), name);
        if (ret && typeof ret.then === 'function') {
          ret.then(function (r) {
            finish(r && r.errno, r && r.stdout, r && r.stderr);
          }, function (error) {
            if (done) return;
            done = true;
            delete window[name];
            reject(error);
          });
        }
      } catch (error) {
        delete window[name];
        reject(error);
      }
    });
  }

  function initBridge() {
    // The manager may inject the bridge after the page starts, so give the
    // global a short window before falling back to the module API.
    return new Promise(function (resolve) {
      var waited = 0;
      (function poll() {
        if (window.ksu && typeof window.ksu.exec === 'function') {
          execCmd = legacyExec;
          resolve(true);
          return;
        }
        if (waited >= 2000) { resolve(false); return; }
        waited += 100;
        setTimeout(poll, 100);
      })();
    }).then(function (ready) {
      if (ready) return true;
      return Promise.race([
        import('kernelsu').then(function (mod) {
          if (mod && typeof mod.exec === 'function') {
            installExec(mod.exec);
            return true;
          }
          return false;
        }).catch(function () { return false; }),
        new Promise(function (resolve) { setTimeout(function () { resolve(false); }, 1500); })
      ]);
    });
  }

  function run(command) {
    if (!execCmd) return Promise.reject(new Error('无 Root 桥接'));
    return execCmd(command);
  }

  function toast(message, bad) {
    var el = $('toast');
    el.textContent = message;
    el.className = 'toast' + (bad ? ' bad' : '');
    el.hidden = false;
    clearTimeout(toast.timer);
    toast.timer = setTimeout(function () { el.hidden = true; }, 2400);
  }

  function banner(message) {
    var el = $('banner');
    if (!message) { el.hidden = true; return; }
    el.textContent = message;
    el.hidden = false;
  }

  function text(id, value) { $(id).textContent = value; }

  /* Reading, restarting and saving share one indeterminate top bar so every
     request that waits on the root shell gives visible feedback. */
  var loadingCount = 0;
  var progressTimer = null;

  function beginLoading() {
    loadingCount += 1;
    if (loadingCount === 1) {
      clearTimeout(progressTimer);
      progressTimer = setTimeout(function () {
        if (loadingCount > 0 && $('progress')) $('progress').hidden = false;
      }, 120);
    }
  }

  function endLoading() {
    loadingCount = Math.max(0, loadingCount - 1);
    if (loadingCount === 0) {
      clearTimeout(progressTimer);
      if ($('progress')) $('progress').hidden = true;
    }
  }

  /* Inline spinner + "动作中…" label for buttons and the autostart switch. */
  function markBusy(elId, label) {
    var el = elId ? $(elId) : null;
    if (!el) return function () {};
    var isCheckbox = el.type === 'checkbox';
    var target = isCheckbox ? el.closest('.switch') : el;
    var original = el.textContent;
    if (target) target.classList.add('loading');
    if (!isCheckbox) el.textContent = label + '中…';
    return function () {
      if (target) target.classList.remove('loading');
      if (!isCheckbox) el.textContent = original;
    };
  }

  function kindLabel(kind) {
    return { wifi: 'WiFi', mobile: '移动数据', ethernet: '有线/USB', none: '无网络' }[kind] || '其他';
  }

  function stateLabel(state, enabled) {
    if (state === 'running') return '运行中';
    if (state === 'disabled') return '已停用';
    if (state === 'stopped') return '已停止';
    if (state === 'unconfigured') return '未配置';
    return '异常';
  }

  function escapeHtml(value) {
    return String(value).replace(/[&<>"']/g, function (ch) {
      return { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[ch];
    });
  }

  function renderPeers(peers) {
    var list = $('peers');
    var items = (peers || []).filter(function (peer) { return peer && peer.cost !== 'Local'; });
    text('peerCount', String(items.length));
    if (!items.length) {
      list.innerHTML = '<li class="empty">暂无对端，等待中继握手</li>';
      return;
    }
    list.innerHTML = items.map(function (peer) {
      var meta = [peer.ipv4 || '—', peer.tunnel_proto || '', peer.lat_ms && peer.lat_ms !== '-' ? peer.lat_ms + ' ms' : '']
        .filter(Boolean).join(' · ');
      var tag = peer.cost === 'relay' ? '中继' : 'P2P';
      return '<li><span class="name">' + escapeHtml(peer.hostname || '未命名') + '</span>' +
        '<span class="tag">' + tag + '</span>' +
        '<span class="meta">' + escapeHtml(meta) + '</span></li>';
    }).join('');
  }

  function renderConfig(config) {
    if (!configFilled && config) {
      $('fName').value = config.name || '';
      var fixed = config.fixedPeers || (config.peer ? [config.peer] : []);
      $('fPeer').value = fixed.join('\n');
      $('fIpv4').value = config.ipv4 || '';
      $('fEncryption').checked = !!config.encryption;
      $('fExitNode').checked = !!config.exitNode;
      $('fAcceptDns').checked = !!config.acceptDns;
      $('fUpnp').checked = !!config.upnpOff;
      $('secretHint').textContent = config.secretSet ? '已保存，仅在更换密钥时填写' : '尚未设置密钥';
      $('configHint').textContent = '网络 ' + (config.name || '—');
      configFilled = true;
    }
  }

  function fmtClock(epoch) {
    try {
      var d = new Date(epoch * 1000);
      return ('0' + d.getHours()).slice(-2) + ':' + ('0' + d.getMinutes()).slice(-2);
    } catch (error) {
      return '';
    }
  }

  function renderAuto(data) {
    var cfg = data.config || {};
    var auto = cfg.autoPeers || [];
    var info = data.auto || {};
    var parts = [auto.length ? auto.length + ' 个节点' : '无自动节点'];
    if (info.nextRun) parts.push(fmtClock(info.nextRun) + ' 校验');
    text('autoPeers', parts.join(' · '));
    var detail = auto.join('\n');
    var required = info.required || [];
    if (required.length) detail += '\n必保对端: ' + required.join(', ');
    $('autoPeers').title = detail;
  }

  function render(data) {
    $('statePill').textContent = stateLabel(data.state, data.enabled);
    $('statePill').dataset.state = data.state;
    text('version', data.version ? '独立 TUN 组网 · ' + data.version : '独立 TUN 组网');
    text('addr', data.tun && data.tun.up ? data.tun.ipv4 : '未分配');
    text('net', data.net && data.net.iface
      ? kindLabel(data.net.kind) + ' · ' + data.net.iface
      : '无网络');
    var connected = data.connectors ? data.connectors.connected : 0;
    var total = data.connectors ? data.connectors.total : 0;
    text('relay', data.state === 'running' ? connected + ' / ' + total + ' 已连接' : '—');
    text('watcher', data.watcher ? '已启用' : '未运行');
    $('autostart').checked = !!data.enabled;
    $('log').textContent = (data.log || []).join('\n') || '暂无日志';
    renderPeers(data.peers);
    renderAuto(data);
    renderConfig(data.config);

    var running = data.state === 'running';
    $('btnStart').disabled = running || busy;
    $('btnStop').disabled = !running || busy;
    $('btnRestart').disabled = !running || busy;
    $('btnSave').disabled = busy;
  }

  function withTimeout(promise, ms, message) {
    return new Promise(function (resolve, reject) {
      var timer = setTimeout(function () { reject(new Error(message)); }, ms);
      promise.then(function (value) {
        clearTimeout(timer);
        resolve(value);
      }, function (error) {
        clearTimeout(timer);
        reject(error);
      });
    });
  }

  function refresh(quiet) {
    if (!quiet) beginLoading();
    return withTimeout(run('sh ' + SCRIPT + ' status'), 12000, '读取状态超时，请确认已授予 Root 权限')
      .then(function (result) {
        var parsed;
        try { parsed = JSON.parse(result.out); } catch (error) {
          throw new Error(result.err || '状态输出无法解析');
        }
        banner('');
        render(parsed);
        return parsed;
      })
      .catch(function (error) {
        banner('无法读取状态：' + error.message);
        $('statePill').textContent = '异常';
        $('statePill').dataset.state = 'error';
      })
      .finally(function () {
        if (!quiet) endLoading();
      });
  }

  function act(buttonId, label, command, confirmText) {
    if (busy) return;
    if (confirmText && !window.confirm(confirmText)) return;
    busy = true;
    banner('');
    toast(label + '…');
    beginLoading();
    var restore = markBusy(buttonId, label);
    withTimeout(run(command), 25000, label + '超时')
      .then(function (result) {
        if (result.code !== 0) throw new Error(result.err || '命令失败');
        var data;
        try { data = JSON.parse(result.out); } catch (error) { data = null; }
        if (data) render(data); else return refresh(true);
        toast(label + '完成');
      })
      .catch(function (error) {
        toast(label + '失败：' + error.message, true);
      })
      .finally(function () {
        busy = false;
        restore();
        endLoading();
        refresh(true);
      });
  }

  function collectForm() {
    var fixed = $('fPeer').value.split(/[\s,]+/).filter(Boolean).join(',');
    var args = [
      'name=' + $('fName').value.trim(),
      'peer=' + fixed,
      'ipv4=' + $('fIpv4').value.trim(),
      'encryption=' + ($('fEncryption').checked ? 'true' : 'false'),
      'exitNode=' + ($('fExitNode').checked ? 'true' : 'false'),
      'acceptDns=' + ($('fAcceptDns').checked ? 'true' : 'false'),
      'upnp=' + ($('fUpnp').checked ? 'true' : 'false')
    ];
    var secret = $('fSecret').value;
    if (secret) args.push('secret=' + secret);
    return args;
  }

  function saveConfig(event) {
    event.preventDefault();
    if (busy) return;
    if (!$('configForm').reportValidity()) return;
    var args = collectForm();
    var command = 'sh ' + SCRIPT + ' apply ' + args.map(shellQuote).join(' ');
    busy = true;
    toast('保存中…');
    beginLoading();
    var restore = markBusy('btnSave', '保存');
    withTimeout(run(command), 25000, '保存超时')
      .then(function (result) {
        if (result.code !== 0 || result.out.indexOf('SAVED') === -1) {
          throw new Error(result.err || '配置未通过校验');
        }
        $('fSecret').value = '';
        configFilled = false;
        toast('配置已保存');
        return refresh(true);
      })
      .catch(function (error) {
        toast('保存失败：' + error.message.trim(), true);
      })
      .finally(function () {
        busy = false;
        restore();
        endLoading();
      });
  }

  function bind() {
    $('btnStart').addEventListener('click', function () {
      act('btnStart', '启动', 'sh ' + SCRIPT + ' start');
    });
    $('btnRestart').addEventListener('click', function () {
      act('btnRestart', '重启', 'sh ' + SCRIPT + ' restart');
    });
    $('btnStop').addEventListener('click', function () {
      act('btnStop', '停止', 'sh ' + SCRIPT + ' stop', '停止后私有网络会断开，日常联网不受影响。继续？');
    });
    $('autostart').addEventListener('change', function () {
      var on = $('autostart').checked;
      act('autostart', on ? '开启自启' : '关闭自启', 'sh ' + SCRIPT + ' autostart ' + (on ? 'on' : 'off'),
        on ? '' : '关闭后重启手机不会自动加入私有网络。继续？');
    });
    $('configForm').addEventListener('submit', saveConfig);
    document.addEventListener('visibilitychange', function () {
      if (document.hidden) {
        clearInterval(timer);
      } else {
        refresh();
        timer = setInterval(function () { refresh(true); }, 5000);
      }
    });
  }

  initBridge().then(function (ready) {
    bind();
    if (!ready) {
      banner('当前页面没有 Root 桥接。请在 SukiSU / KernelSU 管理器的模块页面打开。');
      $('statePill').textContent = '只读';
      $('statePill').dataset.state = 'disabled';
      ['btnStart', 'btnStop', 'btnRestart', 'btnSave'].forEach(function (id) { $(id).disabled = true; });
      $('autostart').disabled = true;
      return;
    }
    refresh();
    timer = setInterval(function () { refresh(true); }, 5000);
  });
})();
