/**
 * Supabase database contract for the current public schema plus Labya Phase 1.
 *
 * Regenerate after every applied migration with:
 *   supabase gen types typescript --linked --schema public > src/types/database.ts
 *
 * This checked-in shape intentionally lets JavaScript callers adopt typed clients
 * incrementally without changing the current React data-access code.
 */
export type Json =
  | string
  | number
  | boolean
  | null
  | { [key: string]: Json | undefined }
  | Json[];

export type Database = {
  public: {
    Tables: {
      profiles: {
        Row: {
          id: string;
          display_name: string;
          pronouns: string | null;
          timezone: string;
          avatar_path: string | null;
          locale: string;
          onboarding_completed_at: string | null;
          created_at: string;
          updated_at: string;
        };
        Insert: {
          id: string;
          display_name?: string;
          pronouns?: string | null;
          timezone?: string;
          avatar_path?: string | null;
          locale?: string;
          onboarding_completed_at?: string | null;
          created_at?: string;
          updated_at?: string;
        };
        Update: {
          display_name?: string;
          pronouns?: string | null;
          timezone?: string;
          avatar_path?: string | null;
          locale?: string;
          onboarding_completed_at?: string | null;
          updated_at?: string;
        };
        Relationships: [];
      };
      tasks: {
        Row: {
          id: string;
          user_id: string;
          title: string;
          notes: string | null;
          due_date: string | null;
          completed: boolean;
          completed_at: string | null;
          deleted_at: string | null;
          created_at: string;
          updated_at: string;
        };
        Insert: {
          id?: string;
          user_id: string;
          title: string;
          notes?: string | null;
          due_date?: string | null;
          completed?: boolean;
          completed_at?: string | null;
          deleted_at?: string | null;
          created_at?: string;
          updated_at?: string;
        };
        Update: {
          title?: string;
          notes?: string | null;
          due_date?: string | null;
          completed?: boolean;
          completed_at?: string | null;
          deleted_at?: string | null;
          updated_at?: string;
        };
        Relationships: [];
      };
      habits: {
        Row: {
          id: string;
          user_id: string;
          title: string;
          frequency: 'Daily' | 'Weekdays' | 'Weekly';
          archived_at: string | null;
          deleted_at: string | null;
          created_at: string;
          updated_at: string;
        };
        Insert: {
          id?: string;
          user_id: string;
          title: string;
          frequency?: 'Daily' | 'Weekdays' | 'Weekly';
          archived_at?: string | null;
          deleted_at?: string | null;
          created_at?: string;
          updated_at?: string;
        };
        Update: {
          title?: string;
          frequency?: 'Daily' | 'Weekdays' | 'Weekly';
          archived_at?: string | null;
          deleted_at?: string | null;
          updated_at?: string;
        };
        Relationships: [];
      };
      habit_completions: {
        Row: {
          habit_id: string;
          completed_on: string;
          created_at: string;
        };
        Insert: {
          habit_id: string;
          completed_on: string;
          created_at?: string;
        };
        Update: {
          completed_on?: string;
        };
        Relationships: [];
      };
      goals: {
        Row: {
          id: string;
          user_id: string;
          title: string;
          description: string | null;
          area: string;
          target: number;
          progress: number;
          deadline: string | null;
          completed_at: string | null;
          deleted_at: string | null;
          created_at: string;
          updated_at: string;
        };
        Insert: {
          id?: string;
          user_id: string;
          title: string;
          description?: string | null;
          area?: string;
          target?: number;
          progress?: number;
          deadline?: string | null;
          completed_at?: string | null;
          deleted_at?: string | null;
          created_at?: string;
          updated_at?: string;
        };
        Update: {
          title?: string;
          description?: string | null;
          area?: string;
          target?: number;
          progress?: number;
          deadline?: string | null;
          completed_at?: string | null;
          deleted_at?: string | null;
          updated_at?: string;
        };
        Relationships: [];
      };
      notification_preferences: {
        Row: {
          user_id: string;
          push_enabled: boolean;
          email_enabled: boolean;
          in_app_enabled: boolean;
          quiet_hours_start: string | null;
          quiet_hours_end: string | null;
          timezone: string;
          created_at: string;
          updated_at: string;
        };
        Insert: {
          user_id: string;
          push_enabled?: boolean;
          email_enabled?: boolean;
          in_app_enabled?: boolean;
          quiet_hours_start?: string | null;
          quiet_hours_end?: string | null;
          timezone?: string;
          created_at?: string;
          updated_at?: string;
        };
        Update: {
          push_enabled?: boolean;
          email_enabled?: boolean;
          in_app_enabled?: boolean;
          quiet_hours_start?: string | null;
          quiet_hours_end?: string | null;
          timezone?: string;
          updated_at?: string;
        };
        Relationships: [];
      };
      audit_logs: {
        Row: {
          id: string;
          user_id: string;
          action: AuditAction;
          entity_type: AuditEntityType;
          entity_id: string;
          metadata: Json;
          created_at: string;
        };
        Insert: never;
        Update: never;
        Relationships: [];
      };
      user_stats: {
        Row: {
          user_id: string;
          total_xp: number;
          current_level: number;
          tasks_completed: number;
          habits_completed: number;
          goals_completed: number;
          current_streak: number;
          longest_streak: number;
          last_xp_at: string | null;
          created_at: string;
          updated_at: string;
        };
        Insert: never;
        Update: never;
        Relationships: [];
      };
      xp_events: {
        Row: {
          id: string;
          user_id: string;
          action: XpAction;
          entity_type: AuditEntityType;
          entity_id: string;
          source_key: string;
          xp_amount: number;
          created_at: string;
        };
        Insert: never;
        Update: never;
        Relationships: [];
      };
      achievements: {
        Row: {
          id: string;
          code: AchievementCode;
          title: string;
          description: string;
          criteria: Json;
          is_active: boolean;
          created_at: string;
        };
        Insert: never;
        Update: never;
        Relationships: [];
      };
      user_achievements: {
        Row: {
          user_id: string;
          achievement_id: string;
          awarded_at: string;
        };
        Insert: never;
        Update: never;
        Relationships: [];
      };
    };
    Views: Record<string, never>;
    Functions: {
      award_xp: {
        Args: {
          p_user_id: string;
          p_action: XpAction;
          p_entity_type: AuditEntityType;
          p_entity_id: string;
          p_source_key: string;
        };
        Returns: XpAwardResult[];
      };
      award_task_xp: {
        Args: { p_user_id: string; p_task_id: string };
        Returns: XpAwardResult[];
      };
      award_habit_xp: {
        Args: { p_user_id: string; p_habit_id: string; p_completed_on: string };
        Returns: XpAwardResult[];
      };
      award_goal_xp: {
        Args: { p_user_id: string; p_goal_id: string };
        Returns: XpAwardResult[];
      };
      evaluate_achievements: {
        Args: { p_user_id: string };
        Returns: undefined;
      };
      level_for_xp: {
        Args: { p_total_xp: number };
        Returns: number;
      };
      xp_for_action: {
        Args: { p_action: XpAction };
        Returns: number;
      };
    };
    Enums: Record<string, never>;
    CompositeTypes: Record<string, never>;
  };
};

export type AuditAction =
  | 'TASK_CREATED'
  | 'TASK_COMPLETED'
  | 'TASK_DELETED'
  | 'HABIT_CREATED'
  | 'HABIT_COMPLETED'
  | 'HABIT_DELETED'
  | 'GOAL_CREATED'
  | 'GOAL_COMPLETED'
  | 'GOAL_DELETED';
export type XpAction = Extract<AuditAction, 'TASK_COMPLETED' | 'HABIT_COMPLETED' | 'GOAL_COMPLETED'>;
export type AuditEntityType = 'task' | 'habit' | 'goal';
export type AchievementCode =
  | 'FIRST_TASK'
  | 'FIRST_GOAL'
  | 'FIRST_HABIT'
  | 'SEVEN_DAY_STREAK'
  | 'THIRTY_DAY_STREAK'
  | 'ONE_HUNDRED_COMPLETIONS';

export type Tables<
  DefaultSchemaTableNameOrOptions extends keyof Database['public']['Tables'] | { schema: keyof Database },
  TableName extends DefaultSchemaTableNameOrOptions extends { schema: keyof Database }
    ? keyof Database[DefaultSchemaTableNameOrOptions['schema']]['Tables']
    : never = never,
> = DefaultSchemaTableNameOrOptions extends { schema: keyof Database }
  ? Database[DefaultSchemaTableNameOrOptions['schema']]['Tables'][TableName] extends { Row: infer Row }
    ? Row
    : never
  : DefaultSchemaTableNameOrOptions extends keyof Database['public']['Tables']
    ? Database['public']['Tables'][DefaultSchemaTableNameOrOptions] extends { Row: infer Row }
      ? Row
      : never
    : never;

export type TablesInsert<TableName extends keyof Database['public']['Tables']> =
  Database['public']['Tables'][TableName] extends { Insert: infer Insert } ? Insert : never;
export type TablesUpdate<TableName extends keyof Database['public']['Tables']> =
  Database['public']['Tables'][TableName] extends { Update: infer Update } ? Update : never;

export type Profile = Tables<'profiles'>;
export type Task = Tables<'tasks'>;
export type Habit = Tables<'habits'>;
export type HabitCompletion = Tables<'habit_completions'>;
export type Goal = Tables<'goals'>;
export type NotificationPreferences = Tables<'notification_preferences'>;
export type AuditLog = Tables<'audit_logs'>;
export type UserStats = Tables<'user_stats'>;
export type XpEvent = Tables<'xp_events'>;
export type Achievement = Tables<'achievements'>;
export type UserAchievement = Tables<'user_achievements'>;

export type ProfileInsert = TablesInsert<'profiles'>;
export type ProfileUpdate = TablesUpdate<'profiles'>;
export type TaskInsert = TablesInsert<'tasks'>;
export type TaskUpdate = TablesUpdate<'tasks'>;
export type HabitInsert = TablesInsert<'habits'>;
export type HabitUpdate = TablesUpdate<'habits'>;
export type GoalInsert = TablesInsert<'goals'>;
export type GoalUpdate = TablesUpdate<'goals'>;
export type NotificationPreferencesInsert = TablesInsert<'notification_preferences'>;
export type NotificationPreferencesUpdate = TablesUpdate<'notification_preferences'>;

export type XpAwardResult = {
  awarded: boolean;
  total_xp: number;
  current_level: number;
};

export type UserDashboardQuery = {
  profile: Profile | null;
  stats: UserStats | null;
  tasks: Task[];
  habits: Habit[];
  goals: Goal[];
  achievements: Array<UserAchievement & { achievement: Achievement }>;
};
