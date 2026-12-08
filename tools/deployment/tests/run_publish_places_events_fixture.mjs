// Reuses the publish-immediately fixture (same seeded schema and helpers) and
// then installs 202612090008 on top. In-memory PGlite only.
// Usage: deno run --no-lock --no-config --allow-read --allow-write <this file> /abs/path/pglite/dist/index.js
import {readFile,writeFile,rm} from 'node:fs/promises';
const base=await readFile(new URL('./run_ugc_publish_immediately_fixture.mjs',import.meta.url),'utf8');
const marker="  console.log(JSON.stringify({passed,";
if(!base.includes(marker)) throw new Error('base fixture changed');
const extra=String.raw`
  const places=await read('supabase/migrations/202612090008_publish_places_events.sql');
  await system();await db.exec(places);await db.exec(places);
  await check('P1 clean event and venue publish at once and are visible to others',async()=>{
    await login(r.member);const event=await scalar("insert into events(organizer_id,title,venue_id) values(auth.uid(),'Friday live music',$1) returning id",[venue]);
    assert.equal(await status('events',event),'approved');assert.equal(await sees(r[4],'events',event),1);
    await login(r.member);const place=await scalar("insert into venues(owner_id,name) values(auth.uid(),'Member lounge') returning id");
    assert.equal(await status('venues',place),'approved');
  });
  await check('P2 a link or phone number in the text waits for a moderator, who can approve it',async()=>{
    await login(r.member);const event=await scalar("insert into events(organizer_id,title,description,venue_id) values(auth.uid(),'Party','Order at www.spam-example.com',$1) returning id",[venue]);
    assert.equal(await status('events',event),'pending');assert.equal(await sees(r[4],'events',event),0);
    await login(r.member);const place=await scalar("insert into venues(owner_id,name,description) values(auth.uid(),'Call me','9911 2233 call now') returning id");
    assert.equal(await status('venues',place),'pending');
    await review('event',event);assert.equal(await status('events',event),'approved');
  });
  await check('P3 enough distinct reports hide a published event until a moderator restores it',async()=>{
    await login(r.member);const event=await scalar("insert into events(organizer_id,title,venue_id) values(auth.uid(),'Reported night',$1) returning id",[venue]);
    assert.equal(await status('events',event),'approved');
    await system();const need=await scalar('select report_hide_threshold from admin_private.ugc_publish_config');
    for(let i=1;i<=need;i++) await report(r[i],'event',event);
    assert.equal(await status('events',event),'pending');assert.equal(await sees(r[6],'events',event),0);
    await review('event',event);assert.equal(await status('events',event),'approved');
  });
  await check('P4 owner switch restores review-first for events and venues only',async()=>{
    await config('publish_places_events=false');
    await login(r.member);const event=await scalar("insert into events(organizer_id,title,venue_id) values(auth.uid(),'Switch off',$1) returning id",[venue]);
    assert.equal(await status('events',event),'pending');
    assert.equal((await post(r.member,'Still instant')).moderation_status,'approved');
    await config('publish_places_events=true');
  });
`;
const out=new URL('./.tmp_publish_places_events.mjs',import.meta.url);
await writeFile(out,base.replace(marker,extra+marker));
try{await import(out.href);}finally{await rm(out,{force:true});}
