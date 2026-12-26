import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import type { FormEvent, PointerEvent as ReactPointerEvent } from "react";
import type { Session } from "@supabase/supabase-js";
import {
  Gamepad2, Search, Menu, X, ChevronRight, Users, Sparkles, Clock3,
  Ghost, FileSearch, Gamepad, ArrowUpRight, Maximize2, Minimize2,
  UserRound, LogOut, Mail, LockKeyhole, ShieldCheck, AudioWaveform, Music2,
  Volume2, SlidersHorizontal, EyeOff, Copy
} from "lucide-react";
import { isSupabaseConfigured, loadPublishedGames, supabase, type Game } from "./lib/supabase";
import {
  getAudioSettings, unlockAudio, playUiClick, playSuccess, playNotification, playWhoosh,
  setMusicEnabled, setMusicVolume, setSfxVolume, setEffectsEnabled, setReducedMotion,
  type AudioSettings
} from "./lib/audio";

type GameCard = { id:string; title:string; subtitle:string; description:string; players:string; status:"live"|"soon"; category:string; art:string; tag:string; icon:"wolf"|"case"|"game" };
type Profile = { nickname:string; avatar_url:string|null };
type RoomPlayerRow = { id:string; player_id:string; seat_no:number|null; is_ready:boolean; player:{id:string;nickname:string;is_bot:boolean}|null };
type RoomData = { id:string; room_code:string; status:"waiting"|"playing"|"finished"|"closed"; max_players:number; host_player_id:string; created_by:string|null; settings?:{wolf_count?:number}; game:{slug:string;title:string;min_players:number;max_players:number}; players:RoomPlayerRow[] };
type AuthMode = "login"|"signup"|"recover"|"new-password";
const fallbackGames:GameCard[]=[
 {id:"werewolf",title:"WEREWOLF",subtitle:"ใครคือหมาป่าตัวจริง?",description:"เกมจับโกหก อ่านใจเพื่อน และเอาตัวรอดจากค่ำคืนสุดระทึก",players:"5–12 PLAYERS",status:"live",category:"ปาร์ตี้",art:"wolf-art",tag:"POPULAR",icon:"wolf"},
 {id:"cs-files",title:"C.S. FILES",subtitle:"แฟ้มคดีปริศนา",description:"สืบสวน วิเคราะห์หลักฐาน และไขคดีให้ได้ก่อนความจริงจะหายไป",players:"4 PLAYERS",status:"live",category:"สืบสวน",art:"case-art",tag:"MYSTERY",icon:"case"},
 {id:"coming-01",title:"NEW ADVENTURE",subtitle:"การผจญภัยครั้งใหม่",description:"พื้นที่สำหรับเกมใหม่ที่กำลังจะเปิดให้ทุกคนเข้ามาสนุกด้วยกัน",players:"COMING SOON",status:"soon",category:"ใหม่",art:"soon-art",tag:"COMING SOON",icon:"game"}
];
function gameIcon(icon:GameCard["icon"]){return icon==="wolf"?<Ghost/>:icon==="case"?<FileSearch/>:<Gamepad/>;}
function authErrorMessage(message:string){
 const value=message.toLowerCase();
 if(value.includes("invalid login credentials")) return "อีเมลหรือรหัสผ่านไม่ถูกต้อง";
 if(value.includes("user already registered")) return "อีเมลนี้มีบัญชีอยู่แล้ว กรุณาเข้าสู่ระบบ";
 if(value.includes("password")&&value.includes("at least")) return "รหัสผ่านสั้นเกินไป กรุณาตั้งรหัสผ่านใหม่";
 if(value.includes("email")&&value.includes("invalid")) return "รูปแบบอีเมลไม่ถูกต้อง";
 if(value.includes("email not confirmed")) return "กรุณายืนยันอีเมลก่อนเข้าสู่ระบบ";
 if(value.includes("rate limit")) return "มีการขอรหัสหรือส่งอีเมลบ่อยเกินไป กรุณาลองใหม่ภายหลัง";
 return message;
}
type WerewolfPublicPlayer={player_id:string;nickname:string;seat_no:number;is_bot:boolean;is_alive:boolean;is_injured:boolean;is_me:boolean;is_host:boolean};
type WerewolfPublicState={phase:string;phase_updated_at?:string;public_state:{stage?:string;day_number?:number;announcement?:string;framed_player_id?:string|null;winner?:string|null;penalties?:{player_id:string;nickname:string;penalty:string}[];wolf_count?:number};players:WerewolfPublicPlayer[];votes_cast:number};
type WerewolfPrivateRole={role:string;team:string;is_alive:boolean;is_injured:boolean;is_wolf_leader:boolean;witch_heal_used:boolean;witch_poison_used:boolean;seer_result:{players:{nickname:string;result:string}[]} | null;night_action:{action_type:string;target_player_id:string|null;secondary_target_player_id:string|null}|null;vote_action:{action_type:string;target_player_id:string|null}|null;wolf_teammates:string[]};
function werewolfRoleName(role:string){
 const names:Record<string,string>={werewolf:"หมาป่า",seer:"ผู้ทำนาย",bodyguard:"บอดี้การ์ด",witch:"แม่มด",villager:"ชาวบ้าน"};
 return names[role]||"ผู้เล่น";
}
function werewolfRoleDescription(role:string){
 const descriptions:Record<string,string>={
  werewolf:"กลางคืนตัวแทนหมาป่าเลือกได้เพียง 1 อย่าง: โจมตีผู้เล่นหนึ่งคน หรือใส่ร้ายผู้เล่นหนึ่งคน",
  seer:"ทุกคืนเลือกผู้เล่น 2 คนที่แตกต่างกัน ห้ามเลือกตัวเอง แล้วตรวจสอบฝ่ายของทั้งคู่ ผลตรวจเห็นเฉพาะคุณ",
  bodyguard:"ทุกคืนเลือกผู้เล่นหนึ่งคนเพื่อปกป้อง หากต้องรับการโจมตีครั้งแรก ไม่ว่าจะถูกโจมตีเองหรือปกป้องคนอื่น คุณจะบาดเจ็บสาหัสแต่รอดชีวิต",
  witch:"มียารักษา 1 ขวด และยาพิษ 1 ขวด ใช้แต่ละขวดได้ครั้งเดียว จะใช้ทั้งสองอย่างหรือเก็บไว้ก็ได้",
  villager:"คุณไม่มีพลังพิเศษ ใช้การพูดคุย สังเกต และโหวตเพื่อค้นหาหมาป่า"
 };
 return descriptions[role]||"ช่วยกันค้นหาหมาป่าและเอาชีวิตรอด";
}
const werewolfSituationPrompts=[
 {title:"มีเสียงเคาะประตูโรงเตี๊ยมสามครั้ง ทั้งที่ข้างนอกไม่มีใคร",choices:["เปิดประตูดู","ดับตะเกียง","แอบมองทางหน้าต่าง","เรียกคนอื่นมาดู"]},
 {title:"คุณเห็นเงาบางอย่างวิ่งผ่านหลังโบสถ์",choices:["วิ่งตามไป","ซ่อนตัว","ส่งสัญญาณเตือน","ทำเป็นไม่เห็น"]},
 {title:"เสียงหอนดังมาจากป่าหลังหมู่บ้าน",choices:["มองขึ้นไปบนหอคอย","ปิดหน้าต่าง","จุดไฟเพิ่ม","ฟังให้แน่ใจ"]},
 {title:"มีรอยเล็บใหม่อยู่บนประตูบ้านของคุณ",choices:["ตรวจดูรอยเล็บ","ล็อกประตู","ไปถามเพื่อนบ้าน","เฝ้าดูจากในบ้าน"]},
 {title:"ลมหนาวพัดผ่านลานกลางหมู่บ้านจนไฟเกือบดับ",choices:["เติมฟืน","เอามือบังไฟ","เดินไปดูรอบลาน","ถอยเข้าใกล้แสงไฟ"]},
 {title:"อีกาตัวหนึ่งบินมาเกาะป้ายประกาศแล้วจ้องมาที่คุณ",choices:["ไล่มันไป","มองกลับไป","เดินหนี","สังเกตว่ามันคาบอะไรมา"]},
 {title:"ระฆังโบสถ์ดังขึ้นเองทั้งที่ไม่มีคนอยู่ข้างใน",choices:["ไปดูที่โบสถ์","นับเสียงระฆัง","เรียกชาวบ้าน","หลบอยู่ในบ้าน"]},
 {title:"คุณพบจดหมายเปื้อนขี้เถ้าวางอยู่หน้าบ้าน",choices:["เปิดอ่าน","เก็บไว้ก่อน","นำไปให้ที่ลานกลาง","เผาทิ้ง"]},
];
function makeWerewolfAvatarAssignments(players:WerewolfPublicPlayer[],roomId:string){
 const ids=players.map(player=>player.player_id).sort();
 const key=roomId+":"+ids.join("|");
 let seed=2166136261;
 for(const char of key){seed^=char.charCodeAt(0);seed=Math.imul(seed,16777619);}
 const random=()=>{seed+=0x6D2B79F5;let value=seed;value=Math.imul(value^(value>>>15),value|1);value^=value+Math.imul(value^(value>>>7),value|61);return ((value^(value>>>14))>>>0)/4294967296;};
 const avatars=Array.from({length:12},(_,index)=>index);
 for(let i=avatars.length-1;i>0;i--){const j=Math.floor(random()*(i+1));[avatars[i],avatars[j]]=[avatars[j],avatars[i]];}
 const result:Record<string,number>={};
 ids.forEach((id,index)=>{result[id]=avatars[index]??index%12;});
 return result;
}
const werewolfStageSeats:[number,number][]=[
 [7,49],[14,44],[22,41],[30,38],[38,36],[46,35],
 [54,35],[62,36],[70,38],[78,41],[86,44],[93,49]
];
function WerewolfGameView({roomId,roomCode,onLeave,notice,setNotice,isRoomCreator,isSeatedPlayer}:{roomId:string;roomCode:string;onLeave:()=>void;notice:string;setNotice:(s:string)=>void;isRoomCreator:boolean;isSeatedPlayer:boolean}){
 const [game,setGame]=useState<WerewolfPublicState|null>(null);
 const [myRole,setMyRole]=useState<WerewolfPrivateRole|null>(null);
 const [loading,setLoading]=useState(true),[busy,setBusy]=useState(false),[roleRevealed,setRoleRevealed]=useState(false);
 const [wolfAction,setWolfAction]=useState<"wolf_attack"|"wolf_frame">("wolf_attack");
 const [targetOne,setTargetOne]=useState(""),[targetTwo,setTargetTwo]=useState("");
 const [healTarget,setHealTarget]=useState(""),[poisonTarget,setPoisonTarget]=useState("");
 const [voteTarget,setVoteTarget]=useState("");
 const [dragProgress,setDragProgress]=useState(0),[situationChoice,setSituationChoice]=useState<number|null>(null),[clockNow,setClockNow]=useState(Date.now());
 const dragStart=useRef<number|null>(null);
 const refresh=useCallback(async()=>{
  const client=supabase;
  if(!client)return;
  try{
   const stateRequest=client.rpc("get_werewolf_state",{p_room_id:roomId});
   const roleRequest=isSeatedPlayer
    ?client.rpc("get_my_werewolf_role",{p_room_id:roomId})
    :Promise.resolve({data:null,error:null});
   const [stateResult,roleResult]=await Promise.all([stateRequest,roleRequest]);
   if(stateResult.error)throw stateResult.error;
   if(isSeatedPlayer&&roleResult.error)throw roleResult.error;
   setGame(stateResult.data as unknown as WerewolfPublicState);
   setMyRole(isSeatedPlayer?roleResult.data as unknown as WerewolfPrivateRole:null);
  }catch(error){setNotice(error instanceof Error?error.message:"โหลดกระดาน WEREWOLF ไม่สำเร็จ");}
  finally{setLoading(false);}
 },[roomId,setNotice,isSeatedPlayer]);
 useEffect(()=>{
  void refresh();
  const client=supabase;
  if(!client)return;
  const channel=client.channel("mwg-werewolf-"+roomId)
   .on("postgres_changes",{event:"*",schema:"public",table:"game_sessions",filter:"room_id=eq."+roomId},()=>{void refresh();})
   .on("postgres_changes",{event:"*",schema:"public",table:"werewolf_player_public",filter:"room_id=eq."+roomId},()=>{void refresh();})
   .subscribe();
  const timer=window.setInterval(()=>{void client.rpc("central_machine_tick",{p_room_id:roomId}).then(()=>{void refresh();});},3000);
  return()=>{window.clearInterval(timer);void client.removeChannel(channel);};
 },[roomId,refresh]);
 useEffect(()=>{setRoleRevealed(false);setTargetOne("");setTargetTwo("");setHealTarget("");setPoisonTarget("");setVoteTarget("");setSituationChoice(null);},[roomId]);
 useEffect(()=>{const timer=window.setInterval(()=>setClockNow(Date.now()),1000);return()=>window.clearInterval(timer);},[]);
 const players=game?.players??[];
 const rosterSignature=players.map(player=>player.player_id).sort().join("|");
 const avatarAssignments=useMemo(()=>makeWerewolfAvatarAssignments(players,roomId),[roomId,rosterSignature]);
 const stageSeatStart=Math.max(0,Math.floor((12-Math.min(players.length,12))/2));
 const living=players.filter(p=>p.is_alive);
 const framed=players.find(p=>p.player_id===game?.public_state?.framed_player_id);
 const stage=game?.phase||"night";
 const day=game?.public_state?.day_number??1;
 const isAlive=Boolean(myRole?.is_alive);
 const wolfTeammates=myRole?.wolf_teammates??[];
 const wolfTargets=players.filter(p=>p.is_alive&&!p.is_me&&!wolfTeammates.includes(p.nickname));
 const seerTargets=players.filter(p=>p.is_alive&&!p.is_me);
 const guardTargets=players.filter(p=>p.is_alive&&!p.is_me);
 const voteThreshold=Math.floor(living.length/2)+1;
 const phaseName=stage==="night"?"กลางคืน":stage==="day"?"กลางวัน":stage==="voting"?"ช่วงลงคะแนน":stage==="ended"?"จบเกม":"เตรียมเกม";
 const phaseInstruction=stage==="night"?"ผู้เล่นที่มีพลังพิเศษเลือกใช้ความสามารถอย่างลับ ๆ":stage==="day"?"อภิปรายเหตุการณ์เมื่อคืน และเตรียมลงคะแนน":stage==="voting"?"เลือกผู้เล่นที่สงสัยว่าเป็นหมาป่า หรือเลือกงดออกเสียง":stage==="ended"?"ประกาศผลผู้ชนะและบทลงโทษของฝ่ายที่แพ้":"กำลังโหลดสถานะเกม";
 useEffect(()=>{setSituationChoice(null);},[day,stage]);
 const phaseDuration=stage==="night"?30:stage==="day"?45:stage==="voting"?30:0;
 const phaseStartedAt=game?.phase_updated_at?Date.parse(game.phase_updated_at):clockNow;
 const secondsLeft=phaseDuration?Math.max(0,phaseDuration-Math.floor(Math.max(0,clockNow-phaseStartedAt)/1000)):0;
 const timerLabel=String(Math.floor(secondsLeft/60)).padStart(2,"0")+":"+String(secondsLeft%60).padStart(2,"0");
 const situationSeed=[...roomId].reduce((sum,char)=>sum+char.charCodeAt(0),day*13);
 const situation=werewolfSituationPrompts[situationSeed%werewolfSituationPrompts.length];
 const machineSteps=stage==="night"
  ?["หมาป่า · โจมตีหรือใส่ร้าย","ผู้ทำนาย · เลือกตรวจ 2 คน","บอดี้การ์ด · เลือกปกป้อง","แม่มด · รักษาหรือใช้พิษ","เครื่องกลาง · สรุปคืน"]
  :stage==="day"
  ?["เครื่องกลาง · ประกาศผลเมื่อคืน","ชาวบ้าน · อภิปราย 45 วินาที","เครื่องกลาง · เปิดลงคะแนน"]
  :stage==="voting"
  ?["ผู้เล่น · ส่งคะแนนหรืองดออกเสียง","เครื่องกลาง · ตรวจเสียงเกินครึ่ง","เครื่องกลาง · สรุปผลโหวต"]
  :["เครื่องกลาง · ประกาศผู้ชนะ","เครื่องกลาง · สุ่มบทลงโทษฝ่ายแพ้"];
 async function callRpc(name:string,args:Record<string,unknown>,success:string){
  const client=supabase;if(!client)return;
  setBusy(true);
  try{
   const {error}=await client.rpc(name as never,args as never);
   if(error)throw error;
   playSuccess();setNotice(success);await refresh();
  }catch(error){setNotice(error instanceof Error?error.message:"ดำเนินการไม่สำเร็จ");}
  finally{setBusy(false);}
 }
 async function submitNightAction(){
  if(!myRole)return;
  let action="";let target:string|null=null;let secondary:string|null=null;
  if(myRole.role==="werewolf"){action=wolfAction;target=targetOne||null;}
  if(myRole.role==="seer"){action="seer_scan";target=targetOne||null;secondary=targetTwo||null;}
  if(myRole.role==="bodyguard"){action="bodyguard_protect";target=targetOne||null;}
  if(myRole.role==="witch"){action=healTarget||poisonTarget?"witch":"witch_pass";target=healTarget||null;secondary=poisonTarget||null;}
  if(!action){setNotice("บทบาทของคุณไม่มีความสามารถในช่วงนี้");return;}
  await callRpc("submit_werewolf_night_action",{p_room_id:roomId,p_action_type:action,p_target_player_id:target,p_secondary_target_player_id:secondary},"ส่งคำสั่งกลางคืนแล้ว");
 }
 function pointerDown(e:ReactPointerEvent<HTMLButtonElement>){dragStart.current=e.clientY;setDragProgress(0);e.currentTarget.setPointerCapture(e.pointerId);}
 function pointerMove(e:ReactPointerEvent<HTMLButtonElement>){if(dragStart.current!==null&&!roleRevealed){const delta=dragStart.current-e.clientY;setDragProgress(Math.max(0,Math.min(100,delta)));}}
 function pointerUp(e:React.PointerEvent<HTMLButtonElement>){if(dragStart.current!==null){const delta=dragStart.current-e.clientY;if(delta>55)setRoleRevealed(true);else if(delta< -35)setRoleRevealed(false);dragStart.current=null;setDragProgress(0);}}
 const canUseWolf=Boolean(myRole?.role==="werewolf"&&myRole.is_wolf_leader);
 return <div className="room-screen-shell werewolf-game-shell" onPointerDownCapture={(event)=>{unlockAudio();if(event.target instanceof Element&&event.target.closest("button,a"))playUiClick();}}>
  <header className="room-screen-topbar">
   <a className="brand" href="#" onClick={e=>e.preventDefault()}><span className="brand-mark"><Gamepad2 size={22}/></span><span className="brand-type"><b>MY GAME</b><strong>WORLD<span>.</span></strong></span></a>
   <div className="room-screen-actions"><span className="room-live-status"><i/> WEREWOLF LIVE</span><button className="room-copy-code" onClick={()=>{void navigator.clipboard.writeText(roomCode).then(()=>setNotice("คัดลอกรหัสห้องแล้ว")).catch(()=>setNotice("รหัสห้อง: "+roomCode));}}><span>ROOM CODE</span><b>{roomCode}</b><Copy size={14} className="room-copy-symbol"/></button><button className="room-exit-button" onClick={onLeave}><LogOut size={15}/> ออกจากห้อง</button></div>
  </header>
  {loading&&!game?<main className="room-loading"><div className="auth-gate-loader"/><b>กำลังเปิดกระดาน WEREWOLF...</b></main>:!game?<main className="room-loading"><b>ไม่สามารถโหลดข้อมูลเกมได้</b><button onClick={()=>void refresh()}>ลองอีกครั้ง</button></main>:
  <main className="werewolf-main">
   <section className="werewolf-hero">
    <div className="werewolf-hero-art"/>
    <div className="werewolf-hero-content"><div className="eyebrow"><span className="pulse-dot"/> NIGHT {String(day).padStart(2,"0")} / {stage.toUpperCase()}</div><h1>WERE<span>WOLF</span></h1><p>หมู่บ้านแห่งนี้มีใครบางคนกำลังซ่อนตัวอยู่...</p></div>
    <div className={"werewolf-phase-chip "+stage}><span>{stage==="night"?"☾":stage==="day"?"☀":stage==="voting"?"⚑":"★"}</span><b>{phaseName}</b><small>{living.length} คนยังมีชีวิต</small></div>
   </section>
   <section className="werewolf-announcement"><span className="announcement-icon"><Sparkles size={18}/></span><div><span className="micro-label">ประกาศจากกระดานกลาง</span><b>{game.public_state.announcement||phaseInstruction}</b>{framed&&stage!=="night"&&<small>ผู้ถูกใส่ร้าย: {framed.nickname}</small>}</div></section>
   {stage==="night"&&<section className="werewolf-situation-panel">
    <div className="situation-symbol">✦</div>
    <div className="situation-copy"><span className="micro-label">RANDOM VILLAGE MOMENT · สีสันประจำคืน</span><b>{situation.title}</b><small>เลือกคำตอบเพื่อสร้างบรรยากาศเท่านั้น ไม่มีผลต่อบทบาท ความสามารถ หรือคะแนน</small></div>
    {isSeatedPlayer&&<div className="situation-choices">{situation.choices.map((choice,index)=><button type="button" key={choice} className={situationChoice===index?"selected":""} aria-pressed={situationChoice===index} onClick={()=>setSituationChoice(index)}><span>{index+1}</span>{choice}</button>)}</div>}
   </section>}
   {isRoomCreator&&<section className={"central-machine-panel werewolf-game-master-screen "+stage}>
    <div className="werewolf-master-topline">
     <div className="werewolf-master-brand"><span>MY GAME WORLD · AUTOMATED GAME MASTER</span><b>WEREWOLF</b><small>ระบบควบคุมเกมส่วนกลาง · ไม่ใช่ผู้เล่น</small></div>
     <div className={"werewolf-master-phase "+stage}><span>{stage==="night"?"☾":stage==="day"?"☀":stage==="voting"?"⚖":"✦"}</span><div><b>{phaseName}</b><small>คืนที่ {String(day).padStart(2,"0")} · เหลือ {timerLabel}</small></div></div>
     <div className="werewolf-master-alive"><b>{living.length}/{players.length}</b><small>VILLAGERS ALIVE</small></div>
    </div>
    <div className={"werewolf-master-stage "+stage} aria-label="ฉากห้องประชุม Werewolf จากโปรเจกต์ที่อัปโหลด">
     <div className="werewolf-master-background" role="img" aria-label={stage==="day"?"ฉากห้องประชุมกลางวัน":"ฉากห้องประชุมกลางคืน"}/>
     <div className="werewolf-master-light-overlay"/>
     <div className="werewolf-master-top-caption"><span>THE WEREWOLF COUNCIL</span><b>{stage==="night"?"ทุกคนหลับตา · NIGHT PHASE":stage==="day"?"ชาวบ้านตื่นแล้ว · DAY PHASE":stage==="voting"?"ลงคะแนน · VOTING PHASE":"เกมสิ้นสุด · FINAL RESULT"}</b></div>
     <div className="werewolf-master-cast">
      {players.slice(0,12).map((player,index)=>{
       const seatIndex=Math.min(11,stageSeatStart+index);
       const [left,top]=werewolfStageSeats[seatIndex];
       const avatarIndex=avatarAssignments[player.player_id]??index;
       const avatarColumn=avatarIndex%4;
       const avatarRow=Math.floor(avatarIndex/4);
       const backgroundPosition=(avatarColumn/3*100)+"% "+(avatarRow/2*100)+"%";
       return <article key={player.player_id} className={"werewolf-stage-character "+(!player.is_alive?"is-dead":"")+(player.is_injured?" is-injured":"")+(player.is_me?" is-current-player":"")} style={{left:left+"%",top:top+"%"}}>
        <span className="werewolf-stage-seat-no">{String(player.seat_no||index+1).padStart(2,"0")}</span>
        <div className="werewolf-stage-avatar" role="img" aria-label={"ตัวละคร "+player.nickname} style={{backgroundPosition}}/>
        <div className="werewolf-stage-name"><b>{player.nickname}</b><small>{!player.is_alive?"เสียชีวิต":player.is_injured?"บาดเจ็บสาหัส":player.is_bot?"BOT":"ALIVE"}</small></div>
        {player.is_injured&&player.is_alive&&<span className="werewolf-stage-injury">!</span>}
        {!player.is_alive&&<span className="werewolf-stage-dead-label">DEAD</span>}
       </article>;
      })}
     </div>
     <div className="werewolf-master-live-label"><i/> LIVE GAME SESSION · {players.length} PLAYERS</div>
    </div>
    <div className="machine-console werewolf-master-console">
     <div className="machine-console-message"><span className="machine-console-kicker">ประกาศจากเครื่องกลาง</span><b>{game.public_state.announcement||phaseInstruction}</b></div>
     <div className="machine-console-stats"><span>ผู้เล่นเหลือ <b>{living.length}/{players.length}</b></span><span>หมาป่า <b>{game.public_state.wolf_count??(players.length>=10?3:players.length>=7?2:1)}</b></span>{stage==="voting"&&<span>ลงคะแนน <b>{game.votes_cast}/{living.length}</b></span>}</div>
    </div>
    <div className="machine-role-flow"><div className="machine-flow-head"><span className="micro-label">GAME MASTER SEQUENCE</span><b>{stage==="night"?"ลำดับปฏิบัติการกลางคืน":stage==="day"?"ลำดับช่วงกลางวัน":stage==="voting"?"ลำดับการลงคะแนน":"สรุปผลเกม"}</b></div><div className="machine-flow-steps">{machineSteps.map((step,index)=><div key={step} className={"machine-flow-step "+(index===machineSteps.length-1?"final":"")}><span>{String(index+1).padStart(2,"0")}</span><b>{step}</b></div>)}</div></div>
    {stage==="night"&&<div className="machine-situation-summary"><span>✦ เหตุการณ์ประจำคืน</span><b>{situation.title}</b><small>ตัวเลือกทั้ง 4 ข้อเป็นเพียงสีสัน ไม่มีผลต่อกติกา</small></div>}
    {stage!=="ended"&&<div className="machine-autopilot-status"><i/><div><b>เครื่องกลางกำลังควบคุมเกมอัตโนมัติ</b><small>{stage==="night"?"รับคำสั่งลับ · สรุปคืนเมื่อครบ 30 วินาที":stage==="day"?"อภิปราย 45 วินาที · จากนั้นเข้าสู่ช่วงลงคะแนน":"รอเสียงเกินครึ่ง · หมดเวลา 30 วินาทีแล้วสรุปผล"} · เหลือ {timerLabel}</small></div><span>ACTIVE</span></div>}
    {stage==="ended"&&<><div className="machine-game-result"><b>{game.public_state.winner==="village"?"ฝ่ายชาวบ้านชนะ!":"ฝ่ายหมาป่าชนะ!"}</b><span>เครื่องกลางสรุปผลเกมเรียบร้อยแล้ว</span></div>{Array.isArray(game.public_state.penalties)&&<div className="machine-penalty-grid">{game.public_state.penalties.map(p=><div key={p.player_id}><b>{p.nickname}</b><span>{p.penalty}</span></div>)}</div>}</>}
   </section>}
   {isSeatedPlayer&&<div className="werewolf-layout">
    <section className="werewolf-board-panel">
     <div className="werewolf-panel-head"><div><span className="micro-label">VILLAGE BOARD</span><h2>ผู้เล่นในหมู่บ้าน</h2></div><span className="werewolf-count">{living.length} / {players.length} ALIVE</span></div>
     <div className="werewolf-player-grid">
      {players.map((p,index)=><article key={p.player_id} className={"werewolf-player-card "+(!p.is_alive?"dead":"")+(p.is_me?" me":"")+(p.is_injured?" injured":"")}>
       <div className="werewolf-seat">#{String(p.seat_no||index+1).padStart(2,"0")}</div>
       <div className="werewolf-avatar">{p.nickname.slice(0,1).toUpperCase()}</div>
       <div className="werewolf-player-name"><b>{p.nickname}{p.is_me?" (คุณ)":""}</b><span>{p.is_host?"HOST · ": ""}{p.is_bot?"BOT":"PLAYER"}</span></div>
       <div className="werewolf-status-badges">{p.is_injured&&<span className="injured-pill">บาดเจ็บสาหัส</span>}<span className={p.is_alive?"alive-pill":"dead-pill"}>{p.is_alive?"มีชีวิต":"เสียชีวิต"}</span></div>
      </article>)}
     </div>
     <div className="werewolf-board-foot"><span><i className="alive-dot"/> มีชีวิต</span><span><i className="dead-dot"/> เสียชีวิต</span><span><i className="injured-dot"/> บาดเจ็บสาหัส</span></div>
    </section>
    <aside className="werewolf-control-column">
     <section className="werewolf-role-panel">
      <div className="werewolf-panel-head"><div><span className="micro-label">PRIVATE ROLE CARD</span><h2>บทบาทของคุณ</h2></div><span className="lock-label"><LockKeyhole size={13}/> PRIVATE</span></div>
      {!myRole?<div className="werewolf-role-loading">กำลังตรวจสอบบทบาทส่วนตัว...</div>:
       <button className={"werewolf-role-card "+(roleRevealed?"revealed":"")} onPointerDown={pointerDown} onPointerMove={pointerMove} onPointerUp={pointerUp} onPointerCancel={()=>{dragStart.current=null;setDragProgress(0);}} style={{transform:"translateY(-"+(dragProgress*0.3)+"px)"}}>
        {!roleRevealed?<><span className="role-card-seal"><LockKeyhole size={25}/></span><b>ลากการ์ดขึ้นเพื่อเปิด</b><small>YOUR ROLE IS SECRET</small><span className="role-card-hint">อย่าให้ผู้เล่นคนอื่นเห็นหน้าจอของคุณ</span></>:
         <><span className="role-card-seal open"><ShieldCheck size={24}/></span><span className="role-card-team">{myRole.team==="werewolf"?"ฝ่ายหมาป่า":"ฝ่ายชาวบ้าน"}</span><b className="role-card-name">{werewolfRoleName(myRole.role)}</b><small>{werewolfRoleDescription(myRole.role)}</small><span className="role-card-hint">ลากการ์ดลงเพื่อปิดบทบาท</span></>}
       </button>}
      {roleRevealed&&myRole?.seer_result?.players&&<div className="seer-private-result"><b><EyeOff size={14}/> ผลทำนายส่วนตัว</b>{myRole.seer_result.players.map((p,i)=><span key={i}>{p.nickname}: {p.result}</span>)}</div>}
     </section>
     <section className="werewolf-action-panel">
      <div className="werewolf-panel-head"><div><span className="micro-label">YOUR ACTION</span><h2>{phaseName}</h2></div><span className="action-lock"><ShieldCheck size={13}/> SECURE · {timerLabel}</span></div>
      {!isAlive?<div className="werewolf-dead-message"><Ghost size={20}/> คุณเสียชีวิตแล้ว สามารถดูการดำเนินเกมได้ แต่ใช้ความสามารถหรือโหวตไม่ได้</div>:
      stage==="night"?<div className="werewolf-action-content">
       {!roleRevealed?<div className="action-waiting"><LockKeyhole size={17}/> ลากการ์ดบทบาทขึ้นเพื่อเปิดดู และปลดล็อกความสามารถของคุณ</div>:<>
       {myRole?.night_action?<div className="action-submitted"><ShieldCheck size={16}/> ส่งคำสั่งคืนนี้แล้ว สามารถแก้ไขก่อน Host สรุปได้</div>:null}
       {myRole?.role==="werewolf"&&!myRole.is_wolf_leader?<div className="action-waiting">คุณเป็นหมาป่า รอตัวแทนหมาป่าประจำคืนนี้เลือกโจมตีหรือใส่ร้าย</div>:null}
       {canUseWolf&&<><div className="action-choice-row"><button className={wolfAction==="wolf_attack"?"selected":""} onClick={()=>{setWolfAction("wolf_attack");setTargetOne("");}}><SwordsIcon/> โจมตี 1 คน</button><button className={wolfAction==="wolf_frame"?"selected":""} onClick={()=>{setWolfAction("wolf_frame");setTargetOne("");}}><EyeOff size={16}/> ใส่ร้าย 1 คน</button></div><p className="action-help">หมาป่าเลือกได้เพียงหนึ่งอย่างต่อคืนเท่านั้น เพื่อนหมาป่าของคุณ: {wolfTeammates.length?wolfTeammates.join(", "):"คุณเป็นหมาป่าคนเดียว"}</p><div className="target-grid">{wolfTargets.map(p=><button key={p.player_id} className={targetOne===p.player_id?"selected":""} onClick={()=>setTargetOne(p.player_id)}>{p.nickname}</button>)}</div></>}
       {myRole?.role==="seer"&&<><p className="action-help">เลือกผู้เล่น 2 คนที่แตกต่างกัน ห้ามเลือกตัวเอง</p><b className="target-label">คนที่ 1</b><div className="target-grid">{seerTargets.filter(p=>p.player_id!==targetTwo).map(p=><button key={p.player_id} className={targetOne===p.player_id?"selected":""} onClick={()=>setTargetOne(p.player_id)}>{p.nickname}</button>)}</div><b className="target-label">คนที่ 2</b><div className="target-grid">{seerTargets.filter(p=>p.player_id!==targetOne).map(p=><button key={p.player_id} className={targetTwo===p.player_id?"selected":""} onClick={()=>setTargetTwo(p.player_id)}>{p.nickname}</button>)}</div></>}
       {myRole?.role==="bodyguard"&&<><p className="action-help">เลือกหนึ่งคนเพื่อปกป้องในคืนนี้</p><div className="target-grid">{guardTargets.map(p=><button key={p.player_id} className={targetOne===p.player_id?"selected":""} onClick={()=>setTargetOne(p.player_id)}>{p.nickname}</button>)}</div><p className="action-help">การป้องกันครั้งแรกจะทำให้บอดี้การ์ดบาดเจ็บสาหัสแต่ยังรอด</p></>}
       {myRole?.role==="witch"&&<><div className="witch-potion"><div><b>ยารักษา</b><span>{myRole.witch_heal_used?"ใช้ไปแล้ว":"เหลือ 1 ขวด"}</span></div><div className="target-grid">{players.filter(p=>p.is_alive&&!myRole.witch_heal_used).map(p=><button key={p.player_id} className={healTarget===p.player_id?"selected":""} onClick={()=>setHealTarget(healTarget===p.player_id?"":p.player_id)}>{p.nickname}</button>)}</div></div><div className="witch-potion poison"><div><b>ยาพิษ</b><span>{myRole.witch_poison_used?"ใช้ไปแล้ว":"เหลือ 1 ขวด"}</span></div><div className="target-grid">{players.filter(p=>p.is_alive&&!myRole.witch_poison_used).map(p=><button key={p.player_id} className={poisonTarget===p.player_id?"selected":""} onClick={()=>setPoisonTarget(poisonTarget===p.player_id?"":p.player_id)}>{p.nickname}</button>)}</div></div><p className="action-help">เลือกใช้ยาได้ทั้งสองขวดในคืนเดียว หรือกดผ่านเพื่อเก็บยาไว้</p></>}
       {myRole&&["werewolf","seer","bodyguard","witch"].includes(myRole.role)&&isAlive&&(
        (myRole.role!=="werewolf"||myRole.is_wolf_leader)&&
        <button className="werewolf-submit-action" disabled={busy||(myRole.role==="seer"&&(!targetOne||!targetTwo))||(["werewolf","bodyguard"].includes(myRole.role)&&!targetOne)} onClick={()=>void submitNightAction()}>{busy?"กำลังส่ง...":myRole.night_action?"อัปเดตคำสั่งคืนนี้":"ยืนยันคำสั่งกลางคืน"} <ChevronRight size={16}/></button>
       )}
       {myRole?.role==="villager"&&<div className="action-waiting">คืนนี้คุณไม่มีพลังพิเศษ รอฟังประกาศจากกระดานกลาง</div>}
       {myRole?.role==="witch"&&!myRole.night_action&&<button className="werewolf-pass-action" disabled={busy} onClick={()=>void callRpc("submit_werewolf_night_action",{p_room_id:roomId,p_action_type:"witch_pass",p_target_player_id:null,p_secondary_target_player_id:null},"ผ่านการใช้ยาในคืนนี้แล้ว")}>ผ่านคืนนี้ / เก็บยาไว้</button>}
       </>}
      </div>:stage==="day"?<div className="werewolf-action-content"><p className="action-help">พูดคุยกับเพื่อนในวงตามประกาศกลางเกม เมื่อพร้อมแล้ว Host สามารถเปิดการโหวตได้</p>{myRole?.seer_result?.players&&<div className="seer-private-result"><b><EyeOff size={14}/> ผลทำนายส่วนตัว</b>{myRole.seer_result.players.map((p,i)=><span key={i}>{p.nickname}: {p.result}</span>)}</div>}</div>:stage==="voting"?<div className="werewolf-action-content"><p className="action-help">เลือกคนที่สงสัย หรือเลือกงดออกเสียง คะแนนที่ต้องส่งมากกว่าเกินครึ่งของผู้ที่ยังมีชีวิต ({voteThreshold} เสียง)</p><div className="target-grid">{living.filter(p=>!p.is_me).map(p=><button key={p.player_id} className={voteTarget===p.player_id?"selected":""} onClick={()=>setVoteTarget(p.player_id)}>{p.nickname}</button>)}</div><button className={"werewolf-pass-action "+(voteTarget==="skip"?"selected":"")} onClick={()=>setVoteTarget("skip")}>งดออกเสียง</button><button className="werewolf-submit-action" disabled={busy||(!voteTarget&&!myRole?.vote_action)} onClick={()=>void callRpc("submit_werewolf_vote",{p_room_id:roomId,p_target_player_id:voteTarget&&voteTarget!=="skip"?voteTarget:null},"ส่งคะแนนแล้ว")}>{myRole?.vote_action?"เปลี่ยนคะแนน":"ยืนยันคะแนน"} <ChevronRight size={16}/></button>{myRole?.vote_action&&<div className="action-submitted">ส่งคะแนนแล้ว · สามารถแก้ไขก่อน Host สรุปได้</div>}</div>:stage==="ended"?<div className="werewolf-ended-summary"><b>{game.public_state.winner==="village"?"ฝ่ายชาวบ้านชนะ!":"ฝ่ายหมาป่าชนะ!"}</b><p>{game.public_state.announcement}</p><button onClick={onLeave}>กลับไปหน้าเลือกเกม</button></div>:<div className="action-waiting">กำลังเตรียมเกม...</div>}
     </section>
    </aside>
   </div>}
   {stage==="ended"&&Array.isArray(game.public_state.penalties)&&<section className="werewolf-penalty-panel"><div><span className="micro-label">LOSING TEAM CHALLENGE</span><h2>บทลงโทษของฝ่ายแพ้</h2><p>สุ่มแยกให้แต่ละคน อาจได้บทลงโทษซ้ำกัน</p></div><div className="werewolf-penalty-grid">{game.public_state.penalties.map(p=><article key={p.player_id}><b>{p.nickname}</b><span>{p.penalty}</span></article>)}</div></section>}
   <div className="werewolf-bottom-note"><ShieldCheck size={14}/> บทบาทส่วนตัวแสดงเฉพาะบัญชีของคุณ · รหัสห้อง {roomCode}</div>
  </main>}
  {notice&&<div className="toast room-toast" role="status">{notice}<button onClick={()=>setNotice("")} aria-label="ปิด"><X size={15}/></button></div>}
 </div>;
}
function SwordsIcon(){return <Ghost size={16}/>;}

export default function App(){
 const [nickname,setNickname]=useState(()=>localStorage.getItem("mwg_nickname")||"PLAYER");
 const [editingName,setEditingName]=useState(false),[draftName,setDraftName]=useState("");
 const [activeCategory,setActiveCategory]=useState("ทั้งหมด"),[query,setQuery]=useState(""),[mobileMenu,setMobileMenu]=useState(false);
 const [games,setGames]=useState(fallbackGames),[dbState,setDbState]=useState<"loading"|"connected"|"offline">("loading");
 const [notice,setNotice]=useState(""),[roomCode,setRoomCode]=useState(""),[showJoin,setShowJoin]=useState(false);
 const [showCreateRoom,setShowCreateRoom]=useState(false),[selectedGameSlug,setSelectedGameSlug]=useState("werewolf"),[maxPlayersChoice,setMaxPlayersChoice]=useState(8),[wolfCountChoice,setWolfCountChoice]=useState(2);
 const [roomBusy,setRoomBusy]=useState(false),[activeRoomId,setActiveRoomId]=useState<string|null>(null),[activeRoomData,setActiveRoomData]=useState<RoomData|null>(null),[currentPlayerId,setCurrentPlayerId]=useState<string|null>(null);
 const [isFullscreen,setIsFullscreen]=useState(false),[isImmersive,setIsImmersive]=useState(false);
 const [session,setSession]=useState<Session|null>(null),[authReady,setAuthReady]=useState(false);
 const [profile,setProfile]=useState<Profile|null>(null),[profileLoaded,setProfileLoaded]=useState(false);
 const [showAuth,setShowAuth]=useState(false),[showAccount,setShowAccount]=useState(false);
 const [authMode,setAuthMode]=useState<AuthMode>("signup");
 const [authEmail,setAuthEmail]=useState(""),[authPassword,setAuthPassword]=useState(""),[authNickname,setAuthNickname]=useState("");
 const [authBusy,setAuthBusy]=useState(false);
 const [audioSettings,setAudioSettings]=useState<AudioSettings>(()=>getAudioSettings());
 const [showAudio,setShowAudio]=useState(false);
 const appShellRef=useRef<HTMLDivElement|null>(null);
 const userId=session?.user.id??null;

 useEffect(()=>{
  if(notice) playNotification();
 },[notice]);
 useEffect(()=>{
  const sync=()=>{setIsFullscreen(Boolean(document.fullscreenElement));if(document.fullscreenElement)setIsImmersive(false);};
  document.addEventListener("fullscreenchange",sync);
  return()=>document.removeEventListener("fullscreenchange",sync);
 },[]);
 useEffect(()=>{
  let alive=true;
  if(!supabase){setAuthReady(true);return()=>{alive=false;};}
  void supabase.auth.getSession().then(({data,error})=>{
   if(!alive)return;
   setSession(data.session);
   setAuthReady(true);
   if(error)setNotice("ตรวจสอบสถานะสมาชิกไม่สำเร็จ");
  });
  const {data:{subscription}}=supabase.auth.onAuthStateChange((event,nextSession)=>{
   setSession(nextSession);
   if(event==="PASSWORD_RECOVERY"){setAuthMode("new-password");setShowAuth(true);}
  });
  return()=>{alive=false;subscription.unsubscribe();};
 },[]);
 useEffect(()=>{
  let alive=true;
  if(!supabase||!userId){setProfile(null);setProfileLoaded(false);return()=>{alive=false;};}
  setProfileLoaded(false);
  void (async()=>{
   const {data,error}=await supabase.from("profiles").select("nickname,avatar_url").eq("id",userId).maybeSingle();
   if(!alive)return;
   if(error){
    setProfile({nickname:"",avatar_url:null});
    setProfileLoaded(true);
    setNotice("โหลดโปรไฟล์สมาชิกไม่สำเร็จ กรุณาลองเข้าสู่ระบบอีกครั้ง");
    return;
   }
   if(data){
    const nextProfile=data as Profile;
    const meta=session?.user.user_metadata??{};
    const suggested=String(meta.full_name||meta.name||meta.nickname||"").slice(0,18);
    setProfile(nextProfile);setNickname(nextProfile.nickname);
    setDraftName(nextProfile.nickname==="PLAYER"?suggested:nextProfile.nickname);
    if(nextProfile.nickname&&nextProfile.nickname!=="PLAYER") localStorage.setItem("mwg_nickname",nextProfile.nickname);
   }else{
    const meta=session?.user.user_metadata??{};
    const suggested=String(meta.nickname||meta.full_name||meta.name||"").slice(0,18);
    setProfile({nickname:"",avatar_url:String(meta.avatar_url||meta.picture||"")||null});
    setDraftName(suggested);
    if(suggested)setNickname(suggested);
   }
   setProfileLoaded(true);
  })();
  return()=>{alive=false;};
 },[userId]);
 useEffect(()=>{
  let alive=true;
  if(!isSupabaseConfigured){setDbState("offline");return()=>{alive=false;};}
  loadPublishedGames().then(rows=>{
   if(!alive)return;
   if(rows.length)setGames(rows.map((g:Game):GameCard=>{
    const wolf=g.slug==="werewolf",cs=g.slug==="cs-files";
    return{id:g.slug,title:g.title,subtitle:g.tagline||(wolf?"ใครคือหมาป่าตัวจริง?":cs?"แฟ้มคดีปริศนา":"เกมใหม่"),description:g.description||(wolf?"เกมจับโกหกและอ่านใจเพื่อน":cs?"สืบสวนและไขคดี":"เตรียมพบกับเกมใหม่"),players:g.max_players===g.min_players?g.max_players+" PLAYERS":g.min_players+"–"+g.max_players+" PLAYERS",status:g.status==="published"?"live":"soon",category:wolf?"ปาร์ตี้":cs?"สืบสวน":g.category,art:wolf?"wolf-art":cs?"case-art":"soon-art",tag:g.status==="published"?"AVAILABLE":"COMING SOON",icon:wolf?"wolf":cs?"case":"game"};
   }));
   setDbState("connected");
  }).catch(()=>{if(alive)setDbState("offline");});
  return()=>{alive=false;};
 },[]);

 const filtered=useMemo(()=>games.filter(g=>{
  const text=(g.title+" "+g.subtitle+" "+g.description).toLowerCase().includes(query.toLowerCase());
  const cat=activeCategory==="ทั้งหมด"||(activeCategory==="เกมปาร์ตี้"&&g.category==="ปาร์ตี้")||(activeCategory==="สืบสวน"&&g.category==="สืบสวน")||(activeCategory==="เกมใหม่"&&g.status==="soon");
  return text&&cat;
 }),[games,query,activeCategory]);

 async function saveName(){
  const clean=draftName.trim().slice(0,18);
  if(!clean){setNotice("กรุณากรอกชื่อเล่น 1–18 ตัวอักษร");return;}
  if(userId&&supabase){
   const {error}=await supabase.from("profiles").update({nickname:clean,updated_at:new Date().toISOString()}).eq("id",userId);
   if(error){setNotice("บันทึกชื่อสมาชิกไม่สำเร็จ: "+error.message);return;}
   setProfile(prev=>({...prev,nickname:clean,avatar_url:prev?.avatar_url??null}));
  }
  setNickname(clean);localStorage.setItem("mwg_nickname",clean);setEditingName(false);setShowAccount(false);playSuccess();setNotice("บันทึกชื่อผู้เล่นแล้ว");
 }
 const refreshRoom=useCallback(async(id:string,showError=false)=>{
  if(!supabase||!userId)return;
  try{
   const {data:room,error:roomError}=await supabase.from("game_rooms")
    .select("id,room_code,status,max_players,host_player_id,created_by,settings,game:games!game_rooms_game_id_fkey(slug,title,min_players,max_players)")
    .eq("id",id).maybeSingle();
   if(roomError)throw roomError;
   if(!room){setActiveRoomData(null);setNotice("ไม่พบห้องนี้ หรือห้องถูกปิดแล้ว");return;}
   const {data:ownPlayer}=await supabase.from("players").select("id").eq("auth_user_id",userId).maybeSingle();
   setCurrentPlayerId(ownPlayer?.id??null);
   const {data:members,error:memberError}=await supabase.from("room_players")
    .select("id,player_id,seat_no,is_ready,player:players!room_players_player_id_fkey(id,nickname,is_bot)")
    .eq("room_id",id).is("left_at",null).order("seat_no",{ascending:true});
   if(memberError)throw memberError;
   const gameValue=Array.isArray(room.game)?room.game[0]:room.game;
   setActiveRoomData({...room,game:gameValue,players:(members??[]) as unknown as RoomPlayerRow[]} as RoomData);
  }catch(error){
   if(showError)setNotice("โหลดข้อมูลห้องไม่สำเร็จ: "+(error instanceof Error?error.message:"กรุณาลองใหม่"));
  }
 },[userId]);
 useEffect(()=>{
  const client=supabase;
  if(!activeRoomId||!client)return;
  void refreshRoom(activeRoomId,true);
  const channel=client.channel("mwg-room-"+activeRoomId)
   .on("postgres_changes",{event:"*",schema:"public",table:"game_rooms",filter:"id=eq."+activeRoomId},()=>{void refreshRoom(activeRoomId);})
   .on("postgres_changes",{event:"*",schema:"public",table:"room_players",filter:"room_id=eq."+activeRoomId},()=>{void refreshRoom(activeRoomId);})
   .subscribe();
  const timer=window.setInterval(()=>{void client.rpc("central_machine_tick",{p_room_id:activeRoomId}).then(()=>{void refreshRoom(activeRoomId);});},3000);
  return()=>{window.clearInterval(timer);void client.removeChannel(channel);};
 },[activeRoomId,refreshRoom]);
 useEffect(()=>{
  const code=new URLSearchParams(window.location.search).get("room");
  if(!supabase||!userId||!profileLoaded||!profile?.nickname||activeRoomId||!code||code.length!==6)return;
  let cancelled=false;
  void (async()=>{
   const normalizedCode=code.toUpperCase();
   try{
    // Existing members and the room creator can read their own room through RLS.
    // Restore that room directly instead of trying to claim another player seat.
    const {data:existingRoom,error:lookupError}=await supabase.from("game_rooms")
     .select("id,room_code").eq("room_code",normalizedCode).maybeSingle();
    if(cancelled)return;
    if(lookupError)throw lookupError;
    if(existingRoom?.id){
     setRoomCode(existingRoom.room_code);
     setActiveRoomId(existingRoom.id);
     return;
    }
    // A new invitee cannot read the room before joining, so use the join RPC.
    const {data,error}=await supabase.rpc("join_game_room",{p_room_code:normalizedCode});
    if(cancelled)return;
    if(error)throw error;
    const result=Array.isArray(data)?data[0]:data;
    if(result?.room_id){setRoomCode(result.room_code);setActiveRoomId(result.room_id);}
    else throw new Error("ไม่พบห้องที่ต้องการเข้าร่วม");
   }catch(error){
    if(cancelled)return;
    setNotice("กลับเข้าห้องเดิมไม่ได้: "+(error instanceof Error?error.message:"กรุณาตรวจสอบรหัสห้อง"));
    window.history.replaceState({}, "", window.location.pathname);
   }
  })();
  return()=>{cancelled=true;};
 },[userId,profileLoaded,profile?.nickname,activeRoomId]);
 function openGame(g:GameCard){
  if(g.status==="soon"){setNotice("เกมนี้กำลังเตรียมเปิดให้เล่น");return;}
  setSelectedGameSlug(g.id);
  setMaxPlayersChoice(g.id==="cs-files"?4:8);
  setWolfCountChoice(g.id==="werewolf"?2:1);
  setShowCreateRoom(true);
 }
 async function createRoom(){
  if(!supabase){setNotice("ระบบฐานข้อมูลยังไม่พร้อม");return;}
  setRoomBusy(true);
  try{
   const {data,error}=await supabase.rpc("create_game_room",{p_game_slug:selectedGameSlug,p_max_players:maxPlayersChoice,p_wolf_count:selectedGameSlug==="werewolf"?wolfCountChoice:null});
   if(error)throw error;
   const result=Array.isArray(data)?data[0]:data;
   if(!result?.room_id)throw new Error("สร้างห้องไม่สำเร็จ กรุณาลองอีกครั้ง");
   setRoomCode(result.room_code);setActiveRoomId(result.room_id);setActiveRoomData(null);
   setShowCreateRoom(false);playSuccess();setNotice("สร้างห้องสำเร็จ แชร์รหัสให้เพื่อนเข้ามาได้เลย");
   window.history.replaceState({}, "", window.location.pathname+"?room="+encodeURIComponent(result.room_code));
  }catch(error){setNotice(error instanceof Error?error.message:"สร้างห้องไม่สำเร็จ");}
  finally{setRoomBusy(false);}
 }
 async function joinRoom(){
  const code=roomCode.trim().toUpperCase();
  if(code.length!==6){setNotice("รหัสห้องต้องมี 6 ตัวอักษร");return;}
  if(!supabase){setNotice("ระบบฐานข้อมูลยังไม่พร้อม");return;}
  setRoomBusy(true);
  try{
   const {data,error}=await supabase.rpc("join_game_room",{p_room_code:code});
   if(error)throw error;
   const result=Array.isArray(data)?data[0]:data;
   if(!result?.room_id)throw new Error("เข้าร่วมห้องไม่สำเร็จ");
   setRoomCode(result.room_code);setActiveRoomId(result.room_id);setActiveRoomData(null);
   setShowJoin(false);playSuccess();setNotice("เข้าห้องสำเร็จ");
   window.history.replaceState({}, "", window.location.pathname+"?room="+encodeURIComponent(result.room_code));
  }catch(error){setNotice(error instanceof Error?error.message:"เข้าห้องไม่สำเร็จ");}
  finally{setRoomBusy(false);}
 }
 async function joinActiveRoomAsPlayer(){
  if(!supabase||!activeRoomId||!activeRoomData?.room_code)return;
  setRoomBusy(true);
  try{
   const {data,error}=await supabase.rpc("join_game_room",{p_room_code:activeRoomData.room_code});
   if(error)throw error;
   const result=Array.isArray(data)?data[0]:data;
   if(!result?.room_id)throw new Error("เข้าร่วมเป็นผู้เล่นไม่สำเร็จ");
   await refreshRoom(activeRoomId,true);
   playSuccess();
   setNotice("เข้าร่วมห้องในฐานะผู้เล่นแล้ว");
  }catch(error){setNotice(error instanceof Error?error.message:"เข้าร่วมเป็นผู้เล่นไม่สำเร็จ");}
  finally{setRoomBusy(false);}
 }
 async function setMyReady(next:boolean){
  if(!supabase||!activeRoomId)return;
  setRoomBusy(true);
  const {error}=await supabase.rpc("set_room_ready",{p_room_id:activeRoomId,p_is_ready:next});
  if(error)setNotice(error.message);else{playSuccess();void refreshRoom(activeRoomId);}
  setRoomBusy(false);
 }
 async function fillRoomWithBots(){
  if(!supabase||!activeRoomId||!activeRoomData)return;
  const openSeats=activeRoomData.max_players-roomPlayerCount;
  if(openSeats<=0){setNotice("ห้องเต็มแล้ว ไม่มีที่ว่างสำหรับบอท");return;}
  setRoomBusy(true);
  try{
   const {data,error}=await supabase.rpc("add_room_bots",{p_room_id:activeRoomId,p_count:openSeats});
   if(error)throw error;
   await refreshRoom(activeRoomId);
   playSuccess();
   setNotice("เพิ่มบอทเข้าห้องแล้ว "+String(data??openSeats)+" ตัว");
  }catch(error){setNotice(error instanceof Error?error.message:"เพิ่มบอทไม่สำเร็จ");}
  finally{setRoomBusy(false);}
 }
 async function removeRoomBots(){
  if(!supabase||!activeRoomId)return;
  setRoomBusy(true);
  try{
   const {data,error}=await supabase.rpc("remove_room_bots",{p_room_id:activeRoomId});
   if(error)throw error;
   await refreshRoom(activeRoomId);
   playSuccess();
   setNotice("นำบอทออกจากห้องแล้ว "+String(data??0)+" ตัว");
  }catch(error){setNotice(error instanceof Error?error.message:"นำบอทออกไม่สำเร็จ");}
  finally{setRoomBusy(false);}
 }
  async function leaveRoom(){
  if(supabase&&activeRoomId){setRoomBusy(true);const {error}=await supabase.rpc("leave_game_room",{p_room_id:activeRoomId});if(error)setNotice(error.message);setRoomBusy(false);}
  setActiveRoomId(null);setActiveRoomData(null);setRoomCode("");
  window.history.replaceState({}, "", window.location.pathname);
 }
 async function copyRoomCode(){
  if(!activeRoomData?.room_code)return;
  try{await navigator.clipboard.writeText(activeRoomData.room_code);setNotice("คัดลอกรหัสห้องแล้ว");}
  catch{setNotice("คัดลอกไม่ได้ กรุณาจดรหัสห้อง: "+activeRoomData.room_code);}
 }
 async function toggleFullscreen(){
  if(isImmersive){setIsImmersive(false);return;}
  if(document.fullscreenElement){try{await document.exitFullscreen();}catch{setIsFullscreen(false);}return;}
  const root=appShellRef.current as (HTMLDivElement & {requestFullscreen?:()=>Promise<void>})|null;
  if(root?.requestFullscreen){try{await root.requestFullscreen();setIsImmersive(false);}catch{setIsImmersive(true);setNotice("เบราว์เซอร์ไม่อนุญาตเต็มจอ ใช้โหมดเต็มพื้นที่หน้าเว็บแทน");}}
  else{setIsImmersive(true);setNotice("เบราว์เซอร์นี้ไม่รองรับ Fullscreen API ใช้โหมดเต็มพื้นที่หน้าเว็บแทน");}
 }
 async function submitAuth(event:FormEvent<HTMLFormElement>){
  event.preventDefault();
  if(!supabase){setNotice("ยังไม่ได้ตั้งค่าการเชื่อมต่อระบบสมาชิก");return;}
  const email=authEmail.trim().toLowerCase();
  if(!email){setNotice("กรุณากรอกอีเมล");return;}
  setAuthBusy(true);
  try{
   if(authMode==="signup"){
    const clean=authNickname.trim();
    if(clean.length<1||clean.length>18){setNotice("ชื่อผู้เล่นต้องมี 1–18 ตัวอักษร");return;}
    if(authPassword.length<8){setNotice("รหัสผ่านต้องมีอย่างน้อย 8 ตัวอักษร");return;}
    const {data,error}=await supabase.auth.signUp({email,password:authPassword,options:{data:{nickname:clean},emailRedirectTo:window.location.origin}});
    if(error)throw error;
    setAuthPassword("");
    if(data.session){setShowAuth(false);playSuccess();setNotice("สมัครสมาชิกสำเร็จ ยินดีต้อนรับสู่ MY GAME WORLD");}
    else{setAuthMode("login");setNotice("สมัครบัญชีแล้ว กรุณาตรวจอีเมลเพื่อยืนยันบัญชีก่อนเข้าสู่ระบบ");}
   }else if(authMode==="login"){
    const {error}=await supabase.auth.signInWithPassword({email,password:authPassword});
    if(error)throw error;
    setShowAuth(false);setAuthPassword("");playSuccess();setNotice("เข้าสู่ระบบสำเร็จ ยินดีต้อนรับกลับมา");
   }else if(authMode==="recover"){
    const {error}=await supabase.auth.resetPasswordForEmail(email,{redirectTo:window.location.origin});
    if(error)throw error;
    setAuthMode("login");setNotice("ส่งลิงก์ตั้งรหัสผ่านใหม่ไปยังอีเมลแล้ว");
   }else{
    if(authPassword.length<8){setNotice("รหัสผ่านใหม่ต้องมีอย่างน้อย 8 ตัวอักษร");return;}
    const {error}=await supabase.auth.updateUser({password:authPassword});
    if(error)throw error;
    setAuthPassword("");setShowAuth(false);setNotice("เปลี่ยนรหัสผ่านสำเร็จแล้ว");
   }
  }catch(error){
   setNotice(authErrorMessage(error instanceof Error?error.message:"เกิดข้อผิดพลาด กรุณาลองใหม่"));
  }finally{setAuthBusy(false);}
 }
 async function signInWithGoogle(){
  if(!supabase){setNotice("ระบบสมาชิกยังไม่ได้เชื่อมต่อ");return;}
  setAuthBusy(true);
  try{
   const {error}=await supabase.auth.signInWithOAuth({
    provider:"google",
    options:{redirectTo:window.location.origin,queryParams:{prompt:"select_account"}}
   });
   if(error)throw error;
  }catch(error){
   const message=error instanceof Error?error.message:"ไม่สามารถเชื่อมต่อ Google ได้";
   setNotice(message.toLowerCase().includes("provider")?"Google Sign-In ยังไม่ได้เปิดใช้งานใน Supabase กรุณาตั้งค่า Google Client ID และ Secret ก่อน":authErrorMessage(message));
   setAuthBusy(false);
  }
 }
 async function saveFirstNickname(event:FormEvent<HTMLFormElement>){
  event.preventDefault();
  const clean=draftName.trim();
  if(clean.length<1||clean.length>18){setNotice("ชื่อผู้เล่นต้องมี 1–18 ตัวอักษร");return;}
  if(!supabase||!userId){setNotice("ไม่พบข้อมูลบัญชี กรุณาเข้าสู่ระบบใหม่");return;}
  setAuthBusy(true);
  try{
   const meta=session?.user.user_metadata??{};
   const avatar=String(meta.avatar_url||meta.picture||profile?.avatar_url||"")||null;
   const {data,error}=await supabase.from("profiles").update({nickname:clean,avatar_url:avatar,updated_at:new Date().toISOString()}).eq("id",userId).select("nickname,avatar_url").maybeSingle();
   if(error)throw error;
   if(!data)throw new Error("ไม่พบโปรไฟล์สมาชิก กรุณาออกจากระบบแล้วลองใหม่");
   setProfile(data as Profile);setNickname(clean);localStorage.setItem("mwg_nickname",clean);
   playSuccess();setNotice("ตั้งชื่อผู้เล่นเรียบร้อยแล้ว ยินดีต้อนรับ!");
  }catch(error){setNotice("บันทึกชื่อผู้เล่นไม่สำเร็จ: "+(error instanceof Error?error.message:"กรุณาลองใหม่"));}
  finally{setAuthBusy(false);}
 }
 async function signOut(){
  if(!supabase)return;
  const {error}=await supabase.auth.signOut();
  setShowAccount(false);
  if(error)setNotice("ออกจากระบบไม่สำเร็จ: "+error.message);
  else{setProfile(null);setProfileLoaded(false);setAuthMode("login");playSuccess();setNotice("ออกจากระบบแล้ว");}
 }
 function openAuth(mode:AuthMode){setAuthMode(mode);setAuthPassword("");setShowAuth(true);setShowAccount(false);playWhoosh();}
 function refreshAudioSettings(){setAudioSettings(getAudioSettings());}
 function updateMusicEnabled(value:boolean){setMusicEnabled(value);refreshAudioSettings();}
 function updateMusicVolume(value:number){setMusicVolume(value);refreshAudioSettings();}
 function updateSfxVolume(value:number){setSfxVolume(value);refreshAudioSettings();}
 function updateEffects(value:boolean){setEffectsEnabled(value);refreshAudioSettings();}
 function updateReducedMotion(value:boolean){setReducedMotion(value);refreshAudioSettings();}

 const selectedGame=games.find(g=>g.id===selectedGameSlug)||fallbackGames[0];
 const myRoomMember=activeRoomData?.players.find(p=>p.player_id===currentPlayerId);
 const roomReadyCount=activeRoomData?.players.filter(p=>p.is_ready).length??0;
 const roomPlayerCount=activeRoomData?.players.length??0;
 const roomBotCount=activeRoomData?.players.filter(p=>p.player?.is_bot).length??0;
 const requiresNickname=Boolean(session&&profileLoaded&&(!profile?.nickname||profile.nickname.trim()===""||profile.nickname==="PLAYER"));
 const authGateShell=<div className={["app-shell","auth-gate-shell",audioSettings.reducedMotion?"reduce-motion":""].filter(Boolean).join(" ")} onPointerDownCapture={(event)=>{unlockAudio();if(event.target instanceof Element&&event.target.closest("button,a"))playUiClick();}}>
  <div className="ambient ambient-one"/><div className="ambient ambient-two"/>
  <div className="auth-gate-layout">
   <section className="auth-gate-showcase">
    <a className="auth-gate-brand" href="#" aria-label="MY GAME WORLD"><span className="brand-mark"><Gamepad2 size={25}/></span><span className="brand-type"><b>MY GAME</b><strong>WORLD<span>.</span></strong></span></a>
    <div className="auth-gate-kicker"><span className="pulse-dot"/> YOUR WORLD. YOUR GAME. YOUR RULES.</div>
    <h1>โลกของเกม<br/><span>เริ่มต้นที่นี่</span></h1>
    <p>สมัครสมาชิกเพื่อเก็บชื่อผู้เล่น เชื่อมต่อกับเพื่อน และเข้าเล่นเกมใน MY GAME WORLD</p>
    <div className="auth-gate-feature-art">
     <img src="/images/portal-nebula.svg" alt="ภาพแฟนตาซี MY GAME WORLD"/>
     <div className="auth-gate-feature-cards"><div><img src="/images/werewolf-cover.svg" alt="WEREWOLF"/><b>WEREWOLF</b></div><div><img src="/images/cs-files-cover.svg" alt="C.S. FILES"/><b>C.S. FILES</b></div></div>
    </div>
    <div className="auth-gate-benefits"><span><ShieldCheck size={15}/> โปรไฟล์สมาชิกของคุณ</span><span><Users size={15}/> เล่นกับเพื่อนได้ทุกอุปกรณ์</span><span><Sparkles size={15}/> เก็บประวัติการเล่นในอนาคต</span></div>
   </section>
   <section className="auth-gate-card">
    <div className="auth-gate-card-top"><span className="auth-gate-badge"><UserRound size={16}/></span><span className="micro-label">MEMBER ACCESS</span><span className="auth-gate-secure"><ShieldCheck size={13}/> SECURE</span></div>
    <h2>{authMode==="signup"?"สร้างบัญชีสมาชิก":authMode==="recover"?"กู้คืนรหัสผ่าน":"เข้าสู่ระบบ"}</h2>
    <p className="auth-gate-subtitle">{authMode==="signup"?"สมัครสมาชิกก่อน เพื่อปลดล็อกหน้าเกมและชุมชน":authMode==="recover"?"กรอกอีเมลเพื่อรับลิงก์ตั้งรหัสผ่านใหม่":"กลับเข้าสู่ MY GAME WORLD ด้วยบัญชีของคุณ"}</p>
    {authMode!=="recover"&&<button className="google-auth-button" type="button" disabled={authBusy||!supabase} onClick={()=>void signInWithGoogle()}>
     <span className="google-auth-mark">G</span><span>ดำเนินการต่อด้วย Google</span><ArrowUpRight size={16}/>
    </button>}
    {authMode!=="recover"&&<div className="auth-gate-divider"><span/>หรือใช้ {authMode==="signup"?"อีเมลสมัครสมาชิก":"อีเมล"}<span/></div>}
    <form className="auth-gate-form" onSubmit={submitAuth}>
     {(authMode==="signup"||authMode==="login"||authMode==="recover")&&<label className="auth-field"><span><Mail size={14}/> อีเมล</span><input type="email" autoComplete="email" required value={authEmail} onChange={e=>setAuthEmail(e.target.value)} placeholder="name@example.com"/></label>}
     {authMode==="signup"&&<label className="auth-field"><span><UserRound size={14}/> ชื่อผู้เล่น (1–18 ตัวอักษร)</span><input type="text" autoComplete="nickname" required minLength={1} maxLength={18} value={authNickname} onChange={e=>setAuthNickname(e.target.value)} placeholder="ชื่อที่เพื่อนจะเห็นในเกม"/></label>}
     {authMode==="login"||authMode==="signup"?<label className="auth-field"><span><LockKeyhole size={14}/> รหัสผ่าน {authMode==="signup"?"(อย่างน้อย 8 ตัวอักษร)":""}</span><input type="password" autoComplete={authMode==="signup"?"new-password":"current-password"} required minLength={authMode==="signup"?8:1} value={authPassword} onChange={e=>setAuthPassword(e.target.value)} placeholder="กรอกรหัสผ่าน"/></label>:null}
     <button className="primary-btn auth-gate-submit" type="submit" disabled={authBusy||!supabase}>{authBusy?"กำลังดำเนินการ...":authMode==="signup"?"สมัครสมาชิกและเข้าใช้งาน":authMode==="recover"?"ส่งลิงก์กู้คืน":"เข้าสู่ระบบ"} <ChevronRight size={17}/></button>
    </form>
    {authMode==="login"&&<div className="auth-gate-links"><button type="button" onClick={()=>setAuthMode("recover")}>ลืมรหัสผ่าน?</button><button type="button" onClick={()=>{setAuthMode("signup");setAuthPassword("");}}>ยังไม่มีบัญชี? สมัครสมาชิก</button></div>}
    {authMode==="signup"&&<div className="auth-gate-links centered"><span>มีบัญชีอยู่แล้ว?</span><button type="button" onClick={()=>{setAuthMode("login");setAuthPassword("");}}>เข้าสู่ระบบ</button></div>}
    {authMode==="recover"&&<div className="auth-gate-links centered"><button type="button" onClick={()=>setAuthMode("login")}>กลับไปเข้าสู่ระบบ</button></div>}
    {!supabase&&<div className="auth-gate-alert">ระบบสมาชิกยังเชื่อมต่อไม่ได้ กรุณาตรวจสอบการตั้งค่า Supabase</div>}
    {notice&&<div className="auth-gate-alert" role="status">{notice}<button type="button" onClick={()=>setNotice("")} aria-label="ปิดข้อความ"><X size={14}/></button></div>}
    <div className="auth-gate-footer"><ShieldCheck size={14}/> การสมัครสมาชิกปลอดภัยด้วย Supabase Auth</div>
    <nav className="auth-gate-legal-links" aria-label="Legal information"><a href="/privacy.html" target="_blank" rel="noreferrer">นโยบายความเป็นส่วนตัว</a><span>·</span><a href="/terms.html" target="_blank" rel="noreferrer">ข้อกำหนดการใช้งาน</a></nav>
   </section>
  </div>
 </div>;
 const loadingGate=<div className="auth-gate-shell"><div className="auth-gate-loading"><span className="brand-mark"><Gamepad2 size={28}/></span><b>MY GAME WORLD</b><div className="auth-gate-loader"/><span>กำลังตรวจสอบบัญชีสมาชิก...</span></div></div>;
 if(!authReady)return loadingGate;
 if(!session)return authGateShell;
 if(!profileLoaded)return loadingGate;
 if(requiresNickname)return <div className="auth-gate-shell"><div className="ambient ambient-one"/><div className="ambient ambient-two"/><form className="nickname-gate-card" onSubmit={saveFirstNickname}>
  <div className="modal-icon"><UserRound size={28}/></div><div className="eyebrow">ONE LAST STEP</div><h1>ตั้งชื่อผู้เล่นของคุณ</h1><p>ชื่อนี้จะแสดงให้เพื่อนเห็นในห้องเกม สามารถเปลี่ยนภายหลังได้</p>
  <label className="auth-field"><span><UserRound size={14}/> ชื่อผู้เล่น (1–18 ตัวอักษร)</span><input autoFocus required minLength={1} maxLength={18} value={draftName} onChange={e=>setDraftName(e.target.value)} placeholder="ตั้งชื่อที่ใช้ในเกม"/></label>
  <button className="primary-btn auth-gate-submit" type="submit" disabled={authBusy}>{authBusy?"กำลังบันทึก...":"บันทึกชื่อและเข้าสู่เว็บไซต์"} <ChevronRight size={17}/></button>
  {notice&&<div className="auth-gate-alert" role="status">{notice}</div>}
  <button className="nickname-signout" type="button" onClick={signOut}>ใช้บัญชีอื่น / ออกจากระบบ</button>
 </form></div>;
 if(activeRoomId&&(myRoomMember||activeRoomData?.created_by===userId)&&activeRoomData?.game.slug==="werewolf"&&(activeRoomData.status==="playing"||activeRoomData.status==="finished"))return <WerewolfGameView key={activeRoomId} roomId={activeRoomId} roomCode={activeRoomData.room_code} onLeave={()=>void leaveRoom()} notice={notice} setNotice={setNotice} isRoomCreator={activeRoomData.created_by===userId} isSeatedPlayer={Boolean(myRoomMember)}/>;
 if(activeRoomId)return <div className={["room-screen-shell",audioSettings.reducedMotion?"reduce-motion":""].filter(Boolean).join(" ")} onPointerDownCapture={(event)=>{unlockAudio();if(event.target instanceof Element&&event.target.closest("button,a"))playUiClick();}}>
  <header className="room-screen-topbar">
   <a className="brand" href="#" onClick={e=>e.preventDefault()}><span className="brand-mark"><Gamepad2 size={22}/></span><span className="brand-type"><b>MY GAME</b><strong>WORLD<span>.</span></strong></span></a>
   <div className="room-screen-actions">
    <span className="room-live-status"><i/> LIVE ROOM</span>
    <button className="room-copy-code" onClick={copyRoomCode}><span>ROOM CODE</span><b>{activeRoomData?.room_code||roomCode||"------"}</b><Copy size={14} className="room-copy-symbol"/></button>
    <button className="room-exit-button" onClick={()=>void leaveRoom()} disabled={roomBusy}><LogOut size={15}/> ออกจากห้อง</button>
   </div>
  </header>
  {!activeRoomData?<main className="room-loading"><div className="auth-gate-loader"/><b>กำลังโหลดห้องเกม...</b><button onClick={()=>void refreshRoom(activeRoomId,true)}>ลองโหลดอีกครั้ง</button></main>:
   <main className="room-lobby-main">
    <section className="room-lobby-heading">
     <div className="room-lobby-heading-copy">
      <span className="room-lobby-eyebrow"><Ghost size={14}/> WEREWOLF · PRIVATE ROOM</span>
      <h1>{activeRoomData.game.title}</h1>
      <p>หมู่บ้านต้องสาป · รวมตัวเพื่อน ๆ ก่อนเริ่มเกม</p>
     </div>
     <div className="room-lobby-heading-stats">
      <div className="room-lobby-stat"><span>ผู้เล่นในห้อง</span><b>{roomPlayerCount}<small> / {activeRoomData.max_players}</small></b></div>
      <div className="room-lobby-stat"><span>กดพร้อมแล้ว</span><b>{roomReadyCount}<small> คน</small></b></div>
      <div className="room-lobby-stat room-lobby-stat-state"><i/> {activeRoomData.status==="waiting"?"กำลังรอผู้เล่น":"เกมกำลังดำเนินการ"}</div>
     </div>
    </section>
    <div className="room-lobby-columns">
     <section className="room-immersive-panel">
      <div className="room-scene-frame">
       <img className="room-scene-art" src="/images/werewolf-lobby-room.webp" alt="ห้องประชุมมนุษย์หมาป่า โต๊ะกลมสีม่วงทอง"/>
       <div className="room-scene-vignette"/>
       <div className="room-scene-topline">
        <div className="room-scene-brand"><span className="room-scene-moon">☾</span><span><b>THE WOLF COUNCIL</b><small>หมู่บ้านต้องสาป</small></span></div>
        <div className="room-scene-seat-total"><Users size={14}/>{roomPlayerCount} / {activeRoomData.max_players} ที่นั่ง</div>
       </div>
       <div className="room-scene-phase"><span className="room-scene-phase-dot"/> LOBBY · รอเริ่มเกม</div>
       <div className="room-scene-seats">
        {Array.from({length:activeRoomData.max_players},(_,seatIndex)=>{
         const seatNo=seatIndex+1;
         const member=activeRoomData.players.find((item)=>item.seat_no===seatNo);
         const ratio=activeRoomData.max_players<=1?0.5:seatIndex/(activeRoomData.max_players-1);
         const left=5.8+ratio*88.4;
         const spriteX=(seatIndex%4)*100/3;
         const spriteY=Math.floor(seatIndex/4)*50;
         return <div className={"room-scene-seat "+(member?"occupied":"vacant")+(member?.is_ready?" is-ready":"")} key={"seat-"+seatNo} style={{left:left+"%",top:"48%"}}>
          {member?<>
           <div className="room-scene-character" style={{backgroundPosition:spriteX+"% "+spriteY+"%"}}/>
           <div className="room-scene-player-tag">
            <span className="room-scene-seat-number">{String(seatNo).padStart(2,"0")}</span>
            <b title={member.player?.nickname||"ผู้เล่น"}>{member.player?.nickname||"ผู้เล่น"}</b>
            <small>{member.player?.is_bot?"BOT":member.is_ready?"● พร้อมแล้ว":"◌ กำลังรอ"}</small>
           </div>
          </>:<div className="room-scene-empty-tag">
           <span className="room-scene-empty-mark">+</span>
           <b>ที่นั่งว่าง</b><small>SEAT {String(seatNo).padStart(2,"0")}</small>
          </div>}
         </div>;
        })}
       </div>
       <div className="room-scene-center-seal"><span>✦</span><b>THE WOLF COUNCIL</b><small>ทุกคนมีความลับ · ทุกคนมีสิทธิ์รอด</small></div>
       <div className="room-scene-bottomline">
        <span><i/> เครื่องกลางออนไลน์</span>
        <span>รอผู้เล่นให้ครบขั้นต่ำ {activeRoomData.game.min_players} คน</span>
       </div>
      </div>
      <div className="room-scene-info-row">
       <div className="room-machine-owner-card"><span className="machine-owner-emblem">✦</span><div><b>เครื่องกลาง</b><small>SYSTEM HOST · ไม่ใช่ผู้เล่น · ไม่กินที่นั่ง</small></div><span className="machine-owner-live"><i/> ONLINE</span></div>
       <div className="room-scene-info-chip"><span>ที่นั่งทั้งหมด</span><b>{activeRoomData.max_players}</b></div>
       <div className="room-scene-info-chip"><span>ผู้เล่นพร้อม</span><b>{roomReadyCount} / {roomPlayerCount}</b></div>
      </div>
     </section>
     <aside className="room-control-panel">
      <div className="micro-label">ROOM CONTROL</div>
      <h2>เครื่องกลางดูแลห้องนี้</h2>
      <p>ไม่มีผู้เล่นคนใดเป็น Host เครื่องกลางจะเริ่มเกมเองเมื่อมีผู้เล่นครบขั้นต่ำและทุกคนกดพร้อม</p>
      <div className="room-progress-stats"><div><span>จำนวนผู้เล่น</span><b>{roomPlayerCount} / {activeRoomData.game.min_players} ขั้นต่ำ</b></div><div className="room-progress-track"><i style={{width:Math.min(100,roomPlayerCount/activeRoomData.game.min_players*100)+"%"}}/></div><div><span>ผู้เล่นที่พร้อม</span><b>{roomReadyCount} / {roomPlayerCount}</b></div>{roomBotCount>0&&<div className="room-bot-summary"><span>บอททดสอบ</span><b>{roomBotCount} ตัว</b></div>}</div>
      {activeRoomData.status==="waiting"&&<>
       {!myRoomMember?<div className="room-join-seat-panel">
        <div className="room-join-seat-icon"><Users size={21}/></div>
        <b>คุณยังไม่ได้เข้าร่วมเป็นผู้เล่น</b>
        <p>ห้องนี้ถูกสร้างโดยเครื่องกลาง คุณสามารถส่งรหัสให้เพื่อน หรือกดเข้าร่วมเพื่อรับที่นั่งผู้เล่นได้เอง</p>
        <button className="room-join-seat-button" disabled={roomBusy||roomPlayerCount>=activeRoomData.max_players} onClick={()=>void joinActiveRoomAsPlayer()}>{roomBusy?"กำลังเข้าร่วม...":"เข้าร่วมเป็นผู้เล่น"} <ChevronRight size={17}/></button>
        {roomPlayerCount>=activeRoomData.max_players&&<small>ห้องเต็มแล้ว ไม่สามารถเพิ่มผู้เล่นได้</small>}
       </div>:<>
        <div className="room-bot-tools"><div className="room-bot-tools-title"><span className="micro-label">TEST PLAYERS</span><span>{roomBotCount} / {activeRoomData.max_players} BOT</span></div><button className="room-bot-fill-button" disabled={roomBusy||roomPlayerCount>=activeRoomData.max_players} onClick={()=>void fillRoomWithBots()}><Users size={16}/> เติมบอทให้เต็มห้อง</button><button className="room-bot-remove-button" disabled={roomBusy||roomBotCount===0} onClick={()=>void removeRoomBots()}>นำบอทออกทั้งหมด</button><p>บอทจะเข้ามาแทนที่นั่งว่างและกดพร้อมให้อัตโนมัติ</p></div>
        <button className={"room-ready-button "+(myRoomMember.is_ready?"ready":"")} disabled={roomBusy} onClick={()=>void setMyReady(!myRoomMember.is_ready)}>{myRoomMember.is_ready?"ยกเลิกสถานะพร้อม":"ฉันพร้อมแล้ว"} <ChevronRight size={17}/></button>
       </>}
       <div className="room-host-hint"><ShieldCheck size={15}/>{roomPlayerCount<activeRoomData.game.min_players?"เครื่องกลางกำลังรอผู้เล่นให้ครบขั้นต่ำ":roomReadyCount<roomPlayerCount?"เครื่องกลางกำลังรอผู้เล่นทุกคนกดพร้อม":"ทุกคนพร้อมแล้ว เครื่องกลางกำลังเริ่มเกม"}</div>
       {roomPlayerCount<activeRoomData.game.min_players&&<div className="room-validation-note">ต้องมีผู้เล่นอย่างน้อย {activeRoomData.game.min_players} คน</div>}
      </>}
      {activeRoomData.status==="playing"&&<div className="room-started-note"><Sparkles size={19}/><b>เครื่องกลางเริ่มเกมแล้ว</b><span>{myRoomMember?"กำลังเปิดกระดานเกม":"คุณยังไม่ได้เข้าร่วมเป็นผู้เล่นก่อนเริ่มเกม จึงไม่สามารถเข้าสู่รอบนี้ได้"}</span></div>}
      {activeRoomData.status==="closed"&&<div className="room-started-note"><b>ห้องนี้ปิดแล้ว</b><span>Host ออกจากห้องหรือปิดห้องไปแล้ว</span></div>}
      <button className="room-back-button" onClick={()=>void leaveRoom()} disabled={roomBusy}>กลับไปหน้าเลือกเกม</button>
     </aside>
    </div>
   </main>}
  {notice&&<div className="toast room-toast" role="status">{notice}<button onClick={()=>setNotice("")} aria-label="ปิด"><X size={15}/></button></div>}
 </div>;
 return <div ref={appShellRef} className={["app-shell",isImmersive?"immersive":"",audioSettings.reducedMotion?"reduce-motion":""].filter(Boolean).join(" ")} onPointerDownCapture={(event)=>{unlockAudio();if(event.target instanceof Element && event.target.closest("button,a"))playUiClick();}}>
  <div className="ambient ambient-one"/><div className="ambient ambient-two"/>
  <header className="topbar">
   <a className="brand" href="#home"><span className="brand-mark"><Gamepad2 size={22}/></span><span className="brand-type"><b>MY GAME</b><strong>WORLD<span>.</span></strong></span></a>
   <nav className={mobileMenu?"nav-links open":"nav-links"}><a className="active" href="#home" onClick={()=>setMobileMenu(false)}>หน้าหลัก</a><a href="#games" onClick={()=>setMobileMenu(false)}>เกมทั้งหมด</a><a href="#recent" onClick={()=>setMobileMenu(false)}>เล่นล่าสุด</a><a href="#about" onClick={()=>setMobileMenu(false)}>เกี่ยวกับเรา</a></nav>
   <div className="top-actions">
    <button className="audio-top" type="button" onClick={()=>setShowAudio(v=>!v)} aria-expanded={showAudio} title="ตั้งค่าเสียงและเอฟเฟกต์"><AudioWaveform size={17}/><span>เสียง</span></button>
    <button className="fullscreen-toggle" type="button" onClick={toggleFullscreen} aria-label={isFullscreen||isImmersive?"ออกจากเต็มจอ":"เปิดเต็มจอ"} aria-pressed={isFullscreen||isImmersive} title={isFullscreen||isImmersive?"ออกจากเต็มจอ":"เปิดเต็มจอ"}>{isFullscreen||isImmersive?<Minimize2 size={17}/>:<Maximize2 size={17}/>}<span>{isFullscreen||isImmersive?"ออกเต็มจอ":"เต็มจอ"}</span></button>
    <button className="account-top" type="button" disabled={!authReady} onClick={()=>{if(session){setDraftName(nickname);setShowAccount(true);}else openAuth("login");}}><UserRound size={16}/><span>{!authReady?"...":session?(profile?.nickname||nickname):"สมาชิก"}</span></button>
    <button className="join-top" onClick={()=>setShowJoin(true)}>เข้าร่วมห้อง <ArrowUpRight size={15}/></button>
    <button className="mobile-toggle" aria-label="เปิดเมนู" onClick={()=>setMobileMenu(!mobileMenu)}>{mobileMenu?<X/>:<Menu/>}</button>
   </div>
  </header>
  {showAudio&&<section className="audio-panel" aria-label="ตั้งค่าเสียงและเอฟเฟกต์">
   <div className="audio-panel-head"><span><SlidersHorizontal size={16}/> ตั้งค่าเสียงและเอฟเฟกต์</span><button type="button" aria-label="ปิดการตั้งค่าเสียง" onClick={()=>setShowAudio(false)}><X size={17}/></button></div>
   <label className="audio-switch-row"><span><Music2 size={16}/> เพลงพื้นหลัง</span><input type="checkbox" checked={audioSettings.musicEnabled} onChange={e=>updateMusicEnabled(e.target.checked)}/></label>
   <label className="audio-range-row"><span>ระดับเพลง <b>{Math.round(audioSettings.musicVolume*100)}%</b></span><input aria-label="ระดับเสียงเพลง" type="range" min="0" max="1" step="0.01" value={audioSettings.musicVolume} onChange={e=>updateMusicVolume(Number(e.target.value))}/></label>
   <label className="audio-range-row"><span><Volume2 size={15}/> เสียงเอฟเฟกต์ <b>{Math.round(audioSettings.sfxVolume*100)}%</b></span><input aria-label="ระดับเสียงเอฟเฟกต์" type="range" min="0" max="1" step="0.01" value={audioSettings.sfxVolume} onChange={e=>updateSfxVolume(Number(e.target.value))}/></label>
   <label className="audio-switch-row"><span><Sparkles size={16}/> เอฟเฟกต์ภาพและเสียง</span><input type="checkbox" checked={audioSettings.effectsEnabled} onChange={e=>updateEffects(e.target.checked)}/></label>
   <label className="audio-switch-row"><span><EyeOff size={16}/> ลดการเคลื่อนไหว</span><input type="checkbox" checked={audioSettings.reducedMotion} onChange={e=>updateReducedMotion(e.target.checked)}/></label>
   <button className="audio-test" type="button" onClick={()=>playSuccess()}>ทดสอบเสียง <ChevronRight size={15}/></button>
   <p>เพลงจะเริ่มหลังแตะหรือกดหน้าจอครั้งแรก ตามข้อจำกัดการเล่นเสียงของเบราว์เซอร์</p>
  </section>}
  <main id="home">
   <section className="hero hero-enhanced"><div className="hero-copy"><div className="eyebrow"><span className="pulse-dot"/> YOUR WORLD. YOUR GAME. YOUR RULES.</div><h1>เข้าสู่โลกของ<br/><span>เกมที่เล่นด้วยกัน</span></h1><p className="hero-desc">รวมเกมสนุก ๆ ที่จะทำให้ทุกคืนกับเพื่อนของคุณ<br className="desktop-break"/> กลายเป็นเรื่องราวที่ไม่มีวันลืม</p><div className="hero-buttons"><a className="primary-btn" href="#games">เลือกเกมเลย <ChevronRight size={18}/></a><button className="secondary-btn" onClick={()=>setShowJoin(true)}>มีรหัสห้องอยู่แล้ว</button></div><div className="hero-stats"><div><b>02</b><span>GAMES AVAILABLE</span></div><i/><div><b>∞</b><span>FUN MOMENTS</span></div><i/><div><b>FREE</b><span>ALWAYS</span></div></div></div>
    <div className="hero-visual"><img className="portal-art" src="/images/portal-nebula.svg" alt="" aria-hidden="true"/><div className="orbit orbit-a"/><div className="orbit orbit-b"/><div className="hero-emblem"><div className="emblem-inner"><Gamepad2 size={86} strokeWidth={1.1}/><span>MGW</span></div></div><div className="floating-chip chip-one"><span className="chip-icon purple"><Users size={15}/></span><span><b>PLAY TOGETHER</b><small>Connect with friends</small></span></div><div className="floating-chip chip-two"><span className="chip-icon gold"><Sparkles size={15}/></span><span><b>ENDLESS FUN</b><small>New games await</small></span></div><div className="visual-caption">EST. FOR THE PLAYERS</div></div>
   </section>
   <section className="welcome-strip"><div className="welcome-left"><div className="avatar">{session?<ShieldCheck size={19}/>:<Gamepad2 size={19}/>}</div><div><span className="micro-label">{session?"MEMBER ACCOUNT":"GUEST PLAYER"}</span><b>{nickname}</b></div></div><div className="welcome-right">{editingName?<div className="name-edit"><input value={draftName} maxLength={18} placeholder="ชื่อเล่น 1–18 ตัวอักษร" onChange={e=>setDraftName(e.target.value)}/><button onClick={saveName}>บันทึก</button></div>:<button className="text-action" onClick={()=>{setDraftName(nickname==="PLAYER"?"":nickname);setEditingName(true)}}>เปลี่ยนชื่อผู้เล่น <ChevronRight size={14}/></button>}<span className="divider-v"/><span className="connection"><i className={dbState==="connected"?"online":dbState==="offline"?"offline":"waiting"}/>{dbState==="connected"?"CONNECTED":dbState==="offline"?"LOCAL PREVIEW":"CONNECTING"}</span></div></section>
   <section id="games" className="games-section"><div className="section-heading"><div><div className="eyebrow"><span className="tiny-line"/> THE PLAYGROUND</div><h2>เลือกเกมของคุณ<span>.</span></h2><p>หนึ่งโลก หลายเกม ความสนุกไม่มีขีดจำกัด</p></div><div className="game-count"><b>{String(games.filter(g=>g.status==="live").length).padStart(2,"0")}</b><span>AVAILABLE<br/>GAMES</span></div></div>
    <div className="game-tools"><div className="category-tabs">{["ทั้งหมด","เกมปาร์ตี้","สืบสวน","เกมใหม่"].map(c=><button key={c} className={activeCategory===c?"selected":""} onClick={()=>setActiveCategory(c)}>{c}</button>)}</div><label className="search-box"><Search size={16}/><input value={query} onChange={e=>setQuery(e.target.value)} placeholder="ค้นหาเกม..."/></label></div>
    <div className="game-grid">{filtered.map(g=><article key={g.id} className={"game-card "+g.art}><div className="card-topline"><span className={g.status==="live"?"status-live":"status-soon"}><i/>{g.status==="live"?"AVAILABLE":"COMING SOON"}</span><span className="card-tag">{g.tag}</span></div><div className="card-art"><img className="game-art-img" src={g.id==="werewolf"?"/images/werewolf-cover.svg":g.id==="cs-files"?"/images/cs-files-cover.svg":"/images/portal-nebula.svg"} alt="" aria-hidden="true"/><div className="game-art-scrim"/><div className="game-symbol">{gameIcon(g.icon)}{g.icon==="case"&&<span className="case-stamp">CLASSIFIED</span>}{g.icon==="game"&&<Sparkles className="spark"/>}</div><div className="art-floor"/></div><div className="card-info"><div className="card-kicker">{g.category.toUpperCase()} / {g.players}</div><h3>{g.title}</h3><h4>{g.subtitle}</h4><p>{g.description}</p><button className={g.status==="live"?"play-button":"play-button disabled"} onClick={()=>openGame(g)}>{g.status==="live"?"สร้างห้อง":"เร็ว ๆ นี้"} <ChevronRight size={17}/></button></div></article>)}</div>
    {filtered.length===0&&<div className="empty-state">ไม่พบเกมที่ค้นหา ลองใช้คำค้นอื่นดูนะ</div>}
   </section>
   <section id="recent" className="lower-panel"><img className="lobby-preview-art" src="/images/lobby-scene.svg" alt="" aria-hidden="true"/><div className="lower-icon"><Clock3 size={21}/></div><div><span className="micro-label">YOUR GAME HISTORY</span><h3>ทุกการเล่น คือความทรงจำ</h3><p>ประวัติการเล่นจะแสดงที่นี่เมื่อเริ่มเล่นเกม</p></div><span className="history-empty">NO ACTIVITY YET</span></section>
   <footer id="about"><div className="footer-brand"><span className="brand-mark"><Gamepad2 size={19}/></span><b>MY GAME WORLD</b></div><span>MADE FOR FRIENDS. BUILT FOR FUN.</span><span>© 2026 MY GAME WORLD</span></footer>
  </main>
  {notice&&<div className="toast" role="status">{notice}<button aria-label="ปิด" onClick={()=>setNotice("")}><X size={15}/></button></div>}
  {showJoin&&<div className="modal-backdrop" onClick={()=>setShowJoin(false)}><div className="join-modal" onClick={e=>e.stopPropagation()}><button className="modal-close" onClick={()=>setShowJoin(false)}><X/></button><div className="modal-icon"><Users size={26}/></div><div className="eyebrow">JOIN YOUR FRIENDS</div><h2>เข้าร่วมห้องเกม</h2><p>กรอกรหัสห้อง 6 ตัวอักษรที่เพื่อนของคุณส่งมา</p><input className="room-input" value={roomCode} maxLength={6} placeholder="เช่น A1B2C3" onChange={e=>setRoomCode(e.target.value.toUpperCase())}/><button className="primary-btn modal-submit" onClick={joinRoom}>เข้าร่วมห้อง <ChevronRight size={17}/></button></div></div>}
  {showCreateRoom&&<div className="modal-backdrop" onClick={()=>{if(!roomBusy)setShowCreateRoom(false);}}><div className="create-room-modal" onClick={e=>e.stopPropagation()}>
   <button className="modal-close" disabled={roomBusy} onClick={()=>setShowCreateRoom(false)}><X/></button>
   <div className="modal-icon"><Gamepad2 size={26}/></div><div className="eyebrow">CREATE A ROOM</div><h2>สร้างห้อง {selectedGame.title}</h2>
   <p>ตั้งค่าห้องก่อนส่งรหัสเชิญเพื่อนเข้ามาเล่น</p>
   <div className="create-game-summary"><img src={selectedGameSlug==="werewolf"?"/images/werewolf-cover.svg":"/images/cs-files-cover.svg"} alt=""/><div><b>{selectedGame.title}</b><span>{selectedGameSlug==="werewolf"?"เกมปาร์ตี้จับโกหก":"เกมสืบสวนคดีปริศนา"}</span></div></div>
   <div className="create-room-label"><span>จำนวนผู้เล่นสูงสุด</span><b>{selectedGameSlug==="cs-files"?"4 คน":maxPlayersChoice+" คน"}</b></div>
   {selectedGameSlug==="werewolf"?<><div className="player-count-options">{[5,6,7,8,9,10,11,12].map(count=><button type="button" key={count} className={maxPlayersChoice===count?"selected":""} onClick={()=>{setMaxPlayersChoice(count);setWolfCountChoice(count>=10?3:count>=7?2:1);}}>{count}</button>)}</div><div className="create-wolf-settings"><div className="create-room-label"><span>จำนวนหมาป่า</span><b>{wolfCountChoice} ตัว</b></div><div className="wolf-count-options">{Array.from({length:maxPlayersChoice>=10?3:maxPlayersChoice>=7?2:1},(_,index)=>index+1).map(count=><button type="button" key={count} className={wolfCountChoice===count?"selected":""} onClick={()=>setWolfCountChoice(count)}>{count} ตัว</button>)}</div><small>ระบบจะสุ่มบทบาทผู้ทำนาย บอดี้การ์ด แม่มด และชาวบ้านให้อัตโนมัติ</small></div></>:<div className="fixed-player-count"><Users size={16}/> C.S. FILES กำหนดผู้เล่น 4 คนต่อห้อง</div>}
   <div className="create-room-rules"><ShieldCheck size={15}/> เครื่องกลางเป็นเจ้าของห้องโดยไม่กินที่นั่ง ผู้สร้างไม่ถูกนับเป็นผู้เล่น ต้องกดเข้าร่วมห้องแยกต่างหากหากต้องการเล่น</div>
   <button className="primary-btn create-room-submit" disabled={roomBusy} onClick={()=>void createRoom()}>{roomBusy?"กำลังสร้างห้อง...":"สร้างห้องและรับรหัสเชิญ"} <ChevronRight size={17}/></button>
  </div></div>}
  {showAuth&&<div className="modal-backdrop" onClick={()=>{if(!authBusy)setShowAuth(false);}}><div className="auth-modal" onClick={e=>e.stopPropagation()}>
   <button className="modal-close" disabled={authBusy} onClick={()=>setShowAuth(false)}><X/></button>
   <div className="modal-icon"><UserRound size={26}/></div>
   <div className="eyebrow">MY GAME WORLD ACCOUNT</div>
   <h2>{authMode==="signup"?"สมัครสมาชิก":authMode==="recover"?"กู้คืนรหัสผ่าน":authMode==="new-password"?"ตั้งรหัสผ่านใหม่":"เข้าสู่ระบบ"}</h2>
   <p>{authMode==="signup"?"สร้างบัญชีเพื่อเก็บชื่อผู้เล่นและใช้บัญชีเดิมได้ทุกครั้ง":authMode==="recover"?"กรอกอีเมลเพื่อรับลิงก์ตั้งรหัสผ่านใหม่":authMode==="new-password"?"กำหนดรหัสผ่านใหม่สำหรับบัญชีของคุณ":"เข้าสู่ระบบเพื่อกลับไปใช้บัญชี MY GAME WORLD"}</p>
   <form className="auth-form" onSubmit={submitAuth}>
    {(authMode==="login"||authMode==="signup"||authMode==="recover")&&<label className="auth-field"><span><Mail size={14}/> อีเมล</span><input type="email" autoComplete="email" required value={authEmail} onChange={e=>setAuthEmail(e.target.value)} placeholder="name@example.com"/></label>}
    {authMode==="signup"&&<label className="auth-field"><span><UserRound size={14}/> ชื่อผู้เล่น (1–18 ตัวอักษร)</span><input type="text" autoComplete="nickname" required minLength={1} maxLength={18} value={authNickname} onChange={e=>setAuthNickname(e.target.value)} placeholder="ชื่อที่เพื่อนจะเห็นในเกม"/></label>}
    {(authMode==="login"||authMode==="signup"||authMode==="new-password")&&<label className="auth-field"><span><LockKeyhole size={14}/> {authMode==="new-password"?"รหัสผ่านใหม่":"รหัสผ่าน"}{authMode!=="login"?" (อย่างน้อย 8 ตัวอักษร)":""}</span><input type="password" autoComplete={authMode==="signup"?"new-password":authMode==="new-password"?"new-password":"current-password"} required minLength={authMode==="login"?1:8} value={authPassword} onChange={e=>setAuthPassword(e.target.value)} placeholder="กรอกรหัสผ่าน"/></label>}
    <button className="primary-btn auth-submit" type="submit" disabled={authBusy}>{authBusy?"กำลังดำเนินการ...":authMode==="signup"?"สร้างบัญชีสมาชิก":authMode==="recover"?"ส่งลิงก์กู้คืน":authMode==="new-password"?"บันทึกรหัสผ่านใหม่":"เข้าสู่ระบบ"} <ChevronRight size={17}/></button>
   </form>
   {authMode==="login"&&<div className="auth-links"><button onClick={()=>setAuthMode("recover")}>ลืมรหัสผ่าน?</button><button onClick={()=>setAuthMode("signup")}>ยังไม่มีบัญชี? สมัครสมาชิก</button></div>}
   {authMode==="signup"&&<div className="auth-links"><button onClick={()=>setAuthMode("login")}>มีบัญชีอยู่แล้ว? เข้าสู่ระบบ</button></div>}
   {(authMode==="recover"||authMode==="new-password")&&<div className="auth-links"><button onClick={()=>setAuthMode("login")}>กลับไปเข้าสู่ระบบ</button></div>}
   <div className="auth-security"><ShieldCheck size={14}/> ข้อมูลบัญชีจัดเก็บอย่างปลอดภัยด้วยระบบ Supabase Auth</div>
  </div></div>}
  {showAccount&&session&&<div className="modal-backdrop" onClick={()=>setShowAccount(false)}><div className="account-modal" onClick={e=>e.stopPropagation()}>
   <button className="modal-close" onClick={()=>setShowAccount(false)}><X/></button>
   <div className="modal-icon"><ShieldCheck size={26}/></div><div className="eyebrow">MEMBER PROFILE</div><h2>บัญชีสมาชิก</h2><p className="account-email">{session.user.email}</p>
   <label className="auth-field"><span><UserRound size={14}/> ชื่อผู้เล่น (1–18 ตัวอักษร)</span><input value={draftName} maxLength={18} onChange={e=>setDraftName(e.target.value)} /></label>
   <button className="primary-btn auth-submit" onClick={()=>void saveName()}><ShieldCheck size={16}/> บันทึกโปรไฟล์</button>
   <button className="signout-btn" onClick={signOut}><LogOut size={16}/> ออกจากระบบ</button>
  </div></div>}
  {!authReady&&<div className="auth-loading" aria-hidden="true"/>}
 </div>;
}
