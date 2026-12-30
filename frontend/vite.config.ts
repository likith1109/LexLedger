import { defineConfig, loadEnv } from 'vite';
import react from '@vitejs/plugin-react';

export default defineConfig(({mode}) => {
  const target=loadEnv(mode,'..','LEXLEDGER_').LEXLEDGER_API_URL || 'http://127.0.0.1:58000';
  return {plugins:[react()],server:{strictPort:true,proxy:{'/health':target,'/api':target}}};
});
