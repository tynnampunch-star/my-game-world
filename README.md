# MY GAME WORLD

แพลตฟอร์มรวมเกมออนไลน์ Gaming Dark รองรับมือถือและ Desktop

## เริ่มต้นใช้งาน
1. ติดตั้ง Node.js รุ่น LTS
2. รัน `npm install`
3. คัดลอก `.env.example` เป็น `.env.local`
4. ใส่ Supabase URL และ Publishable/anon key ในไฟล์ `.env.local`
5. รัน `npm run dev` หรือ `npm run build`

## Supabase
- Project URL: https://vkwjazsgkteuyhnlcois.supabase.co
- Region: Singapore
- ใช้เฉพาะ Publishable/anon key ฝั่ง browser เท่านั้น ห้ามใส่ service_role หรือ secret key ใน frontend/GitHub
- หน้าเว็บอ่านตาราง games โดยคาดหวัง fields: id,title,description,min_players,max_players,status
- ต้องคง RLS และ policy ที่จำกัดเฉพาะเกม published/coming_soon

## สถานะ
- หน้า Portal และรายการเกม: เริ่มต้นแล้ว
- โหลดรายการเกมจาก Supabase: รองรับเมื่อกำหนด environment variables
- สร้างห้อง/เข้าห้อง: ยังต้องต่อ RPC และทดสอบ
- WEREWOLF และ C.S. FILES: ยังไม่ถือว่าเล่นได้จนกว่า flow จะ implement และทดสอบครบ

## Files to keep
- MWG_001_CORE_PLATFORM_SCHEMA — migration แรก ต้องเก็บไว้
