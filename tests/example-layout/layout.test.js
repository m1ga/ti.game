const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { test } = require('node:test');
const root = path.resolve(__dirname, '../../example');

function fixture(name, density = 2, width = 1920, height = 1048) {
 const windows = [], views = [], objects = [], timers = [];
 function object(props = {}) {
  const value = Object.assign({ children: [], events: {}, rect: {width:380,height:680}, frameCount:16 }, props);
  value.add = children => value.children.push(...(Array.isArray(children) ? children : [children]));
  value.addEventListener = (event, callback) => (value.events[event] ||= []).push(callback);
  value.removeEventListener = (event, callback) => value.events[event] = value.events[event].filter(item => item !== callback);
  value.emit = (event, data) => (value.events[event] || []).forEach(callback => callback(data));
  value.after = (ms, callback) => timers.push(callback);
  const proxy = new Proxy(value, { get(target, key) { return key in target ? target[key] : function () {}; } });
  objects.push(proxy);
  return proxy;
 }
 const Ti = { Platform: {osname:'iphone',displayCaps:{logicalDensityFactor:density,platformHeight:99999}}, UI: {
  FILL:'fill', createWindow(props) {const win=object(props); windows.push(win); return win;},
  createView(props) {const view=object(props);views.push(view);return view;},
  createLabel:object, createButton:object, createTextField:object, createImageView:object,
  createMatrix2D: () => ({scale:(x,y)=>({x,y})})
 }};
 Ti.App=object({});
 const Game = new Proxy({}, {get(target,key) {
  return props => {
   const value=object({...props, kind:key});
   if(key==='createTileLayer') {
    value.width=props.data[0].length*props.tileWidth; value.height=props.data.length*props.tileHeight;
    value.isBlocked=()=>false; value.cellAt=(col,row)=>({x:col*props.tileWidth,y:row*props.tileHeight});
   }
   return value;
  };
 }});
 function load(file) {
  const module={exports:{}};
  vm.runInNewContext(fs.readFileSync(path.join(root,file+'.js'),'utf8'), {
   module,exports:module.exports,Ti, require(id) { if(id==='ti.game')return Game;if(id==='/backnav')return name==='inputmap'?load('backnav'):()=>{};return load(id.slice(1));},
   L:key=>key,String:Object.assign(value=>String(value),{format:key=>key}),
   setTimeout:()=>0,clearTimeout:()=>{},setInterval:()=>0,clearInterval:()=>{},Math,Date,console
  }, {filename:file+'.js'});
  return module.exports;
 }
 load(name)();
 const view=objects.find(item=>item.kind==='createGameView');
 const host=views[0], stage=views[1];
 if(host) {host.rect={width,height};host.emit('postlayout');}
 view.rect={width:stage?380:width,height:stage?680:height};
 const surface={width:view.rect.width*density,height:view.rect.height*density};
 view.emit('resize',surface);
 return {objects,view,host,stage,surface,windows,timers};
}

test('resize fits scene and native overlays without changing running scene bounds',()=>{
 const f=fixture('pool'); const state=f.view.children.slice();
 for(const [width,height] of [[320,480],[390,844],[768,1024],[1024,768],[1366,1024],[1920,1048],[2560,1080],[640,1600]]) {
  f.host.rect={width,height}; f.host.emit('postlayout');
  const scale=f.stage.transform;
  assert.equal(scale.x,scale.y);
  assert.ok(f.stage.width*scale.x <= width+0.001);
  assert.ok(f.stage.height*scale.y <= height+0.001);
  assert.equal(f.stage.width,380);assert.equal(f.stage.height,680);
  assert.deepEqual(f.view.children,state,'resizing must preserve balls and game state');
 }
 f.windows[0].emit('close'); assert.equal(f.host.events.postlayout.length,0);
});

test('Plinko has a continuous chip-sized gap through every staggered peg row',()=>{
 for(const [width,height] of [[320,480],[390,844],[768,1024],[1920,1048],[2560,1080],[640,1600]]) {
 const f=fixture('plinko',2,width,height);f.timers[0]();
 const pegs=f.objects.filter(item=>item.collisionGroup==='peg'&&item.hitboxShape==='circle');
 const chip=f.objects.find(item=>item.collisionGroup==='chip');
 assert.equal(pegs.length,86);assert.ok(chip);
 assert.ok(pegs[0].width/2<=20.000001,'pins stay at most 20 view points wide');
 const authoredPeg=Math.max(5,Math.round(f.surface.width*.92/9*.28));
 const authoredChip=Math.max(9,Math.round(f.surface.width*.92/9*.46));
 assert.ok(Math.abs(chip.width/pegs[0].width-authoredChip/authoredPeg)<.001,'keep the mobile chip/pin proportions');
 if(width===390&&height===844){assert.equal(pegs[0].width,authoredPeg);assert.equal(chip.width,authoredChip);}
 for(let a=0;a<pegs.length;a++)for(let b=a+1;b<pegs.length;b++) {
  const p=pegs[a],q=pegs[b];
  const gap=Math.hypot(p.x-q.x,p.y-q.y)-(p.width+q.width)*0.9/2;
  assert.ok(gap > chip.width*0.9,`a chip must fit at ${width}x${height}`);
 }
 }
});

test('Angled impacts changes the face angle and target without changing the launch',()=>{
 const {view,objects}=fixture('push-boxes',2,360,688);
 const click=title=>objects.find(s=>s.title===title).emit('click');
 view.removeAllSprites=()=>{view.children.length=0;};
 const speed=view.children[0].velocityX;
 assert.ok(speed>0);
 function check(angle,shape,rightAngle=0) {
  assert.equal(objects.find(s=>s.title==='push_right').visible,shape==='rotatedRect');
  const bodies=view.children;
  assert.deepEqual(bodies.map(s=>s.mass),[1,1,1,3]);
  for(const [brick,target] of [[bodies[0],bodies[1]],[bodies[2],bodies[3]]]) {
   assert.ok(brick.x<target.x);
   if(shape==='circle') {
    // At first contact the ball's centre must project onto the face midpoint.
    const tilt=angle*Math.PI/180, radius=target.width*target.hitboxScale/2;
    const midpointY=brick.y+brick.width/2*Math.sin(tilt);
    const contactY=target.y-radius*Math.sin(tilt);
    const alongFace=(contactY-midpointY)/Math.cos(tilt);
    assert.ok(Math.abs(alongFace)<1e-6, 'off-centre contact by '+alongFace+' px');
   } else {
    assert.equal(target.y,brick.y);
   }
   assert.equal(brick.hitboxShape,'rotatedRect');
   assert.equal(brick.rotation,angle);
   assert.equal(brick.velocityX,speed);
   assert.equal(target.hitboxShape,shape);
   assert.equal(target.rotation,rightAngle);
   assert.equal(target.velocityX,0);
   assert.ok(brick.solidWith.includes(target.collisionGroup) && target.solidWith.includes(brick.collisionGroup));
   assert.ok(brick.solidMode==='push' && target.solidMode==='push');
  }
 }
 check(-25,'circle');
 click('push_angle'); check(0,'circle');
 click('push_angle'); check(25,'circle');
 click('push_blocks');
 for(const tilt of [25,-25,0]) {
  for(const other of [18,-18,0]) {
   check(tilt,'rotatedRect',other);
   click('push_right');
  }
  click('push_left');
 }
 click('push_right');
 view.children[0].x=9999;
 click('push_again'); check(25,'rotatedRect',-18);
 click('push_balls'); check(25,'circle');
 click('push_blocks'); check(25,'rotatedRect',-18);
});

test('all sixteen Pool balls start within the vertical felt, with cue below rack',()=>{
 const f=fixture('pool');const {width:W,height:H}=f.surface;
 const balls=f.objects.filter(item=>item.collisionGroup==='ball');assert.equal(balls.length,16);
 const rail=Math.max(12,Math.round(W*.035)),margin=Math.max(12,Math.round(W*.045));
 for(const ball of balls){const r=ball.width*.9/2;assert.ok(ball.x-r>=margin+rail&&ball.x+r<=W-margin-rail);assert.ok(ball.y-r>=H*.19+rail&&ball.y+r<=H*.84-rail);}
 assert.ok(balls[0].y > Math.max(...balls.slice(1).map(ball=>ball.y)));
});

test('Tile Map keeps a readable walker scale and moves HUD after window resizing',()=>{
 for(const density of [1,2,3]){
  const f=fixture('tilemap',density);const walker=f.objects.find(item=>item.solidWith?.includes?.('water'));
  assert.equal(walker.width/density,32);
  const before=f.view.children.length;
  f.view.emit('resize',{width:640*density,height:900*density});
  assert.equal(f.view.children.length,before,'do not recreate the map on resize');
  const title=f.objects.find(item=>item.text==='120 x 90 TILES - ONE LAYER');assert.equal(title.x,320*density);
 }
});

test('all launcher demos use the full canvas except the portrait Pool table',()=>{
 const launcher=fs.readFileSync(path.join(root,'app.js'),'utf8');
 const names=Array.from(launcher.matchAll(/start: require\('\/([^']+)'\)/g),match=>match[1]).filter(name=>name!=='inputmap');
 const demos=fs.readdirSync(root).filter(file=>file.endsWith('.js') && file!=='inputmap.js' && file!=='backnav.js' &&
  fs.readFileSync(path.join(root,file),'utf8').includes("require('/backnav')"));
 assert.deepEqual(names.map(name=>name+'.js').sort(),demos.sort());
 for(const name of names)for(const [width,height] of [[320,480],[390,844],[768,1024],[1920,1048],[2560,1080],[640,1600]]){
  const f=fixture(name,2,width,height);
  for(const item of f.view.children){
   for(const key of ['x','y','width','height']){
    if(typeof item[key]==='number')assert.ok(Number.isFinite(item[key]),`${name}: invalid ${key}`);
   }
  }
  assert.equal(Boolean(f.stage),name==='pool',`${name}: only Pool needs a portrait stage`);
 }
});

test('Display scale places the target in surface pixels after taps and resizes',()=>{
 for(const density of [1,2,3]){
  const {view}=fixture('display-scale',density,400,200);
  const [pattern,horizontal,vertical]=view.children;
  assert.deepEqual([pattern.width,pattern.height],[400*density,200*density]);
  view.emit('tap',{x:221.3,y:86.8});
  for(const line of [horizontal,vertical])assert.deepEqual([line.x,line.y],[221,87]);
  view.emit('resize',{width:900,height:1800});
  assert.deepEqual([horizontal.x,vertical.y],[450,900]);
 }
});

test('Text instructions fit while the ball moves inside its camera dead zone',()=>{
 for(const [width,height] of [[390,844],[1920,1048],[2560,720]]){
 const f=fixture('text',2,width,height);
 const block=f.objects.find(item=>typeof item.text==='string'&&item.text.startsWith('DRAG THE BALL'));
 const tag=f.objects.find(item=>item.text==='THE BALL');
 const ball=f.objects.find(item=>item.kind==='createSprite'&&item.draggable);
 const title=f.objects.find(item=>item.text==='TEXT DEMO');
 // Reserve vertical space for the three instruction lines, tag and ball.
 const blockBottom=block.y+3*12*block.lineSpacing*block.scale/2;
 assert.ok(blockBottom<ball.y-Math.min(f.surface.width,f.surface.height)*.09-6*tag.scale,'instructions must clear the attached tag');
 assert.ok(ball.width<=f.surface.height*.14,'ball must fit a short window');
 assert.ok(title.scale*12<f.surface.height*.08,'title must fit its top margin');
 const displayedWidth=block.maxWidth*block.scale;
 assert.ok(Number.isFinite(displayedWidth));
 for(const center of [.35,.5,.65]){
  assert.ok(center*f.surface.width-displayedWidth/2>=0);
  assert.ok(center*f.surface.width+displayedWidth/2<=f.surface.width);
 }
 }
});


test('Platformer reserves the native control area using canvas density',()=>{
 for(const density of [1,2,3])for(const [width,height] of [[390,844],[1920,1048]]){
  const f=fixture('platformer',density,width,height);
  const floor=f.view.children.find(item=>item.collisionGroup==='solid'&&item.width===f.surface.width);
  assert.equal(floor.height,130*density);
 }
});

test('Maze leaves room for both HUD labels above and below its tiles',()=>{
 for(const [width,height] of [[320,480],[768,1024],[1920,1048],[2560,1080]]){
  const f=fixture('maze',2,width,height);
  const title=f.objects.find(item=>item.text==='TAP A TILE - A* FINDS THE WAY');
  const score=f.objects.find(item=>item.text==='CAUGHT 0');
  assert.ok(title.y-title.scale*8>0);
  assert.ok(score.y+score.scale*8<f.surface.height);
 }
});

test('Sprite lighting keeps the deck between lights and respects lights off during resize',()=>{
 const {view,objects}=fixture('lighting');
 const byBlend=mode=>view.children.find(s=>s.blend===mode);
 const upper=byBlend('lightAccent'),lower=byBlend('light'),deck=byBlend('litCover');
 assert.ok(lower.zIndex<deck.zIndex && deck.zIndex<upper.zIndex);
 let target;
 upper.animate=e=>{target=e;};
 view.emit('tap',{x:45,y:87});
 assert.deepEqual([target.x,target.y],[45,87]);
 const toggle=objects.find(s=>s.title==='light_off');
 toggle.emit('click');
 assert.ok(!upper.visible && !lower.visible);
 view.removeAllSprites=()=>{view.children.length=0;};
 view.emit('resize',{width:860,height:540});
 assert.equal(view.children.length,6);
 assert.ok(!byBlend('light').visible && !byBlend('lightAccent').visible);
 toggle.emit('click');
 assert.ok(byBlend('light').visible && byBlend('lightAccent').visible);
});

test('foreground art fits its vertical space in wide windows',()=>{
 for(const [width,height] of [[390,844],[1920,1048],[2560,1080]]){
  const basic=fixture('basic',2,width,height);
  const ghost=basic.view.children.find(item=>item.opacity===0.6);
  assert.ok(ghost.y-ghost.height/2>=0,'Basic ghost must stay above the top edge');
  const blend=fixture('blend',2,width,height);
  const spark=blend.view.children.find(item=>item.sheet?.image==='assets/spark.png'&&item.blend==='normal');
  assert.ok(spark.height<=blend.surface.height*.16,'blend rows must not cover neighboring rows');
  const point=fixture('pointclick',2,width,height);
  const tree=point.view.children.find(item=>item.sheet?.image==='assets/oak.png'&&item.opacity!==0);
  assert.ok(tree.y-tree.height/2>=0,'adventure tree must fit above its trunk base');
  const rhythm=fixture('rhythm',2,width,height);
  const pad=rhythm.view.children.find(item=>item.sheet?.image==='assets/pad.png');
  assert.ok(pad.y+pad.height/2<=rhythm.surface.height,'rhythm pads must fit below the hit line');
 }
});

test('actors and clocks remain inside short wide scenes',()=>{
 const width=2560,height=720;
 for(const name of ['flip','hitbox','rope','worldwrap']){
  const f=fixture(name,2,width,height);
  const actors=f.view.children.filter(item=>item.kind==='createSprite'&&(typeof item.animations==='object'||item.draggable===true));
  for(const actor of actors){
   if(actor.visible===false)continue;
   assert.ok(actor.y-actor.height/2>=0,`${name}: actor crosses the top of the canvas`);
  }
 }
 const f=fixture('timescale',2,width,height);
 const ball=f.view.children.find(item=>item.solidWith?.includes?.('floor'));
 const clock=f.objects.find(item=>item.text==='REAL 0s');
 assert.ok(ball.y-ball.height/2>clock.y+clock.scale*8,'the bouncing ball must clear the clocks at its initial apex');
});

test('Bingo Drum preserves ball, launcher and impulse proportions across viewports',()=>{
 for(const [width,height] of [[390,844],[768,1024],[1920,1048],[2560,1080]]){
  const f=fixture('drum',2,width,height);
  const drum=f.view.children.find(item=>item.collisionGroup==='drum');
  const ball=f.view.children.find(item=>item.collisionGroup==='ball');
  const launcher=f.view.children.find(item=>item.collisionGroup==='drum-launcher');
  const diameter=drum.width/.88;
  assert.ok(Math.abs(ball.width/diameter-.095)<1/diameter);
  assert.equal(launcher.width,ball.width*.9);
  ball.velocityX=0;ball.velocityY=0;
  ball.emit('collision',{group:'drum-launcher'});
  assert.ok(ball.velocityY/diameter>=-3.600001&&ball.velocityY/diameter<=-3);
  const kicked=ball.velocityY;
  ball.emit('collision',{group:'drum-launcher'});
  assert.equal(ball.velocityY,kicked,'a sustained contact must not repeatedly add impulses');
 }
});

function motionDemo() {
 const f=fixture('motion-replay');
 const {view,objects,timers}=f;
 const [,source,ghost]=view.children;
 const control=title=>objects.find(s=>s.title===title);
 const replay=control('motion_play'),compare=control('motion_compare');
 const hint=objects.find(s=>s.text==='motion_hint');
 const plays=[],delays=[];
 let take=0;
 view.after=(ms,fn)=>{delays.push(ms);return timers.push(fn);};
 view.beginMotionTrack=s=>s===source;
 view.motionCrossing=()=>145;
 view.motionTrackTime=()=>825.3;
 view.splitMotionTrack=(time,keep)=>time===825.3 && keep ? 'take'+(++take) : null;
 view.playMotionTrack=(s,z,data,duration)=>{
  assert.equal(s,ghost);
  assert.equal(z,-1);
  plays.push([data,duration]);
  return true;
 };
 return {...f,source,ghost,replay,compare,hint,plays,delays};
}

test('Motion replay records only drags, plays on release and replays the latest valid take',()=>{
 const {view,source,objects,timers,plays,delays,replay,hint}=motionDemo();
 assert.ok(!objects.some(s=>s.title==='motion_track'));
 assert.equal(replay.enabled,false);
 source.emit('press');source.emit('release');
 assert.equal(timers.length,0);
 source.emit('dragstart');
 assert.equal(hint.text,'motion_drag');
 assert.equal(timers.length,0);
 source.emit('dragend');
 assert.deepEqual(plays,[['take1',825]]);
 assert.deepEqual(delays,[826]);
 assert.equal(hint.text,'motion_cross');
 source.emit('dragstart');
 timers.shift()(); // stale playback completion
 assert.equal(hint.text,'motion_drag');
 assert.equal(replay.enabled,false);
 source.emit('dragend');
 timers.shift()();
 assert.equal(replay.enabled,true);
 view.motionTrackTime=()=>0;
 source.emit('dragstart');source.emit('dragend');
 replay.emit('click');
 assert.deepEqual(plays,[['take1',825],['take2',825],['take2',825]]);
});

test('Motion replay waits for a second drag to start the ghost and keeps the saved track',()=>{
 const {view,source,ghost,timers,plays,replay,compare,hint}=motionDemo();
 let captures=0,compared=0,exported=0;
 view.startMotionCapture=s=>{captures++;return s===source;};
 view.playMotionCapture=s=>{compared++;ghost.visible=true;return s===ghost;};
 view.endMotionCapture=save=>{
  if(save){exported++;return 'header\n1,0,1,2,0,0,0,0,0,2,,,,\n2,0,1,2,0,0,0,0,0,2,4,6,0,1\n';}
 };
 source.emit('dragstart');source.emit('dragend');
 compare.emit('click');
 timers.shift()();
 assert.equal(captures,0);
 assert.equal(compare.title,'motion_cancel');
 compare.emit('click');
 assert.equal(compare.title,'motion_compare');
 compare.emit('click');
 source.emit('dragstart');
 assert.equal(captures,1);
 source.emit('dragend');
 assert.equal(view.timeScale,0);
 assert.equal(hint.text,'motion_ready');
 source.emit('press');source.emit('release');
 assert.equal(compared,0);
 assert.equal(timers.length,0);
 source.emit('dragstart');
 assert.equal(compared,1);
 assert.equal(view.timeScale,1);
 assert.equal(hint.text,'motion_ghost');
 source.emit('dragend');
 source.emit('dragstart');source.emit('dragend');
 assert.equal(compared,1);
 timers.shift()();
 assert.equal(exported,0);
 ghost.visible=false;
 timers.shift()();
 assert.equal(exported,1);
 assert.equal(hint.text,'motion_result');
 replay.emit('click');
 assert.deepEqual(plays,[['take1',825],['take1',825]]);
});

test('Motion replay restores scene time when leaving a pending comparison',()=>{
 for(const exit of ['cancel','resize','close','failure']){
  const {view,windows,compare,source,timers}=motionDemo();
  view.startMotionCapture=()=>true;
  view.playMotionCapture=()=>false;
  compare.emit('click');
  source.emit('dragstart');source.emit('dragend');
  assert.equal(view.timeScale,0);
  if(exit==='cancel') compare.emit('click');
  if(exit==='resize') view.emit('resize',{width:640,height:960});
  if(exit==='close') windows[0].emit('close');
  if(exit==='failure') source.emit('dragstart');
  assert.equal(view.timeScale,1,exit);
  assert.equal(compare.title,'motion_compare');
  assert.equal(timers.length,0);
 }
});

test('Motion replay invalidates gestures and callbacks on resize and close',()=>{
 const {windows,view,source,replay,timers,plays,hint}=motionDemo();
 source.emit('dragstart');
 view.emit('resize',{width:640,height:960});
 source.emit('dragend');
 assert.equal(plays.length,0);
 assert.equal(replay.enabled,false);
 source.emit('dragstart');source.emit('dragend');
 windows[0].emit('close');
 timers.shift()();
 assert.notEqual(hint.text,'motion_done');
});

test('Path ship and Raycast actors fit a short wide canvas',()=>{
 const pathScene=fixture('path',2,2560,720);
 const ship=pathScene.view.children.find(item=>item.sheet?.image==='assets/ship.png');
 assert.ok(ship.height/2<=pathScene.surface.height*.06+1,'ship must fit at the top of its path');
 const ray=fixture('raycast',2,2560,720);
 const turret=ray.view.children.find(item=>item.sheet?.image==='assets/ship.png');
 assert.ok(turret.y+turret.height/2<=ray.surface.height,'turret must fit at the bottom');
 const walker=ray.view.children.find(item=>item.sheet?.image==='assets/walker.png');
 const platform=ray.view.children.find(item=>item.collisionGroup==='ground');
 assert.ok(Math.abs(walker.y+walker.height/2-(platform.y-platform.height/2))<=1,'ledge probe walker starts at the platform surface');
});
